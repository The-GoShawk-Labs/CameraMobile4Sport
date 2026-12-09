package com.goshawk.volleylive.stream

import android.content.Context
import android.graphics.BitmapFactory
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.util.Log
import android.util.Range
import android.view.OrientationEventListener
import android.view.Surface
import android.view.WindowManager
import com.pedro.common.AudioCodec
import com.pedro.common.ConnectChecker
import com.pedro.common.VideoCodec
import com.pedro.encoder.input.gl.render.filters.`object`.ImageObjectFilterRender
import com.pedro.encoder.input.video.CameraCallbacks
import com.pedro.encoder.input.video.CameraHelper
import com.pedro.encoder.utils.CodecUtil
import com.pedro.encoder.utils.gl.AspectRatioMode
import com.pedro.library.base.Camera2Base
import com.pedro.library.base.recording.RecordController
import com.pedro.library.rtmp.RtmpCamera2
import com.pedro.library.util.BitrateAdapter
import com.pedro.library.view.GlStreamInterface
import com.pedro.library.view.OpenGlView
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Hardware-accelerated RTMP/RTMPS streaming service powered by pedroSG94/RootEncoder (v2.5.4).
 * - Zero software CPU encoding (strictly hardware MediaCodec H.264 + AAC).
 * - Full dynamic orientation support (Landscape 16:9 / 1920x1080 and Portrait 9:16 / 1080x1920).
 * - Offscreen / SurfaceTexture OpenGL ES pipeline via RtmpCamera2 (GlStreamInterface).
 * - Hardware OpenGL scoreboard burn-in using ImageObjectFilterRender + VolleyballScoreboardBitmapRenderer.
 * - Texture upload (filter.setImage) triggered EXCLUSIVELY on score change or 1s match clock tick.
 * - 6 broadcast anchor positions (2 rows x 3 columns) relative to active video stream canvas.
 */
class RootEncoderLiveStreamService(
    private val context: Context,
    private val openGlView: OpenGlView? = null
) : ConnectChecker {

    companion object {
        private const val TAG = "RootEncoderStream"
        private const val SAFE_MARGIN_X_PERCENT = 3.0f
        private const val SAFE_MARGIN_Y_PERCENT = 3.0f
    }

    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private var rtmpCamera2: RtmpCamera2? = null
    private var scoreboardFilter: ImageObjectFilterRender? = null
    private var sharedPreviewSurfaceTexture: SurfaceTexture? = null
    private var sharedPreviewSurface: Surface? = null

    private var orientationListener: OrientationEventListener? = null
    @Volatile
    private var deviceOrientationDegrees = -1
    @Volatile
    private var explicitPortraitOverride: Boolean? = null
    @Volatile
    private var currentZoomLevel: Float = 1.0f

    @Volatile
    private var currentWidth = 1920
    @Volatile
    private var currentHeight = 1080
    @Volatile
    private var currentFps = 30
    @Volatile
    private var currentVideoBitrate = 6_800_000
    @Volatile
    private var currentAudioBitrate = 128_000
    @Volatile
    private var currentAudioSampleRate = 48_000
    @Volatile
    private var currentGopSeconds = 2.0f
    @Volatile
    private var currentAnchorPosition = "topLeft"
    @Volatile
    private var currentScoreboardStyle = "tvProBroadcast"
    @Volatile
    private var isOverlayVisible = true
    @Volatile
    private var overlayScaleFactor = 1.0f
    @Volatile
    private var isAudioMuted = false
    @Volatile
    private var isStabilizationEnabled = true
    @Volatile
    private var exposureCompensationSteps = 0
    @Volatile
    private var isExposureLocked = false
    @Volatile
    private var isFocusLocked = false
    @Volatile
    private var burnScoreboardOnRecord = true

    private var renderer = VolleyballScoreboardBitmapRenderer(1920, 1080)
    private var lastScoreboardData = VolleyballScoreboardData()

    private var bitrateAdapter: BitrateAdapter? = null

    private var reconnectJob: Job? = null
    private var aeFpsJob: Job? = null
    private var keyframeJob: Job? = null
    @Volatile
    private var isReconfiguring = false
    @Volatile
    private var isStartingStream = false
    @Volatile
    private var isReconnectingNative = false
    @Volatile
    private var hasTerminalError = false
    private var lastEndpointUrl: String? = null
    private var retryCount = 0
    private val maxRetries = 120
    private val maxReconnectDurationMs = 30 * 60 * 1000L // 30 minut ciągłego ponawiania podczas meczu
    private var reconnectStartedAtMs = 0L
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    @Volatile
    private var isUserStopped = false
    @Volatile
    private var isStreamingActive = false
    @Volatile
    private var isRecordingActive = false
    @Volatile
    private var currentRecordPath: String? = null
    @Volatile
    private var cachedCapabilities: Map<String, Any>? = null

    fun isRecording(): Boolean = rtmpCamera2?.isRecording ?: isRecordingActive
    fun isStreaming(): Boolean = rtmpCamera2?.isStreaming ?: isStreamingActive

    var onStatusEvent: ((status: String, details: Map<String, Any>?) -> Unit)? = null

    init {
        try {
            System.setProperty("java.net.preferIPv4Stack", "true")
            System.setProperty("java.net.preferIPv6Addresses", "false")
        } catch (_: Exception) {}
        ensureCameraInstance()
        initOrientationListener()
    }

    /**
     * Binds a Flutter TextureRegistry SurfaceTexture so the hardware OpenGL pipeline
     * renders both to the MediaCodec GraphicBufferSource and the local PIP/preview widget.
     * Guarantees surface continuity: safely de-attaches old surface before attaching new surface.
     */
    @Synchronized
    fun setSharedPreviewSurfaceTexture(surfaceTexture: SurfaceTexture?) {
        val camera = rtmpCamera2
        val glStream = camera?.glInterface as? GlStreamInterface
        try {
            glStream?.deAttachPreview()
        } catch (e: Exception) {
            Log.w(TAG, "deAttachPreview warning in setSharedPreviewSurfaceTexture: ${e.message}")
        }

        sharedPreviewSurface?.release()
        sharedPreviewSurface = null
        sharedPreviewSurfaceTexture = surfaceTexture

        if (surfaceTexture != null) {
            surfaceTexture.setDefaultBufferSize(currentWidth.coerceAtLeast(1), currentHeight.coerceAtLeast(1))
            val newSurface = Surface(surfaceTexture)
            sharedPreviewSurface = newSurface
            if (camera != null && (camera.isStreaming || camera.isOnPreview || camera.isRecording)) {
                attachSharedPreviewIfPossible(camera)
            }
        }
    }

    @Synchronized
    private fun attachSharedPreviewIfPossible(camera: RtmpCamera2) {
        val glStream = camera.glInterface as? GlStreamInterface ?: return
        val st = sharedPreviewSurfaceTexture ?: return
        val surface = sharedPreviewSurface?.takeIf { it.isValid } ?: Surface(st).also {
            sharedPreviewSurface = it
        }
        try {
            glStream.deAttachPreview()
            st.setDefaultBufferSize(currentWidth.coerceAtLeast(1), currentHeight.coerceAtLeast(1))
            val isPortrait = currentHeight > currentWidth
            glStream.setAspectRatioMode(AspectRatioMode.Adjust)
            glStream.setIsPortrait(isPortrait)
            glStream.setPreviewResolution(currentWidth, currentHeight)
            glStream.attachPreview(surface)
            Log.i(TAG, "attachSharedPreviewIfPossible: preview surface successfully attached ($currentWidth x $currentHeight)")
        } catch (e: Exception) {
            Log.w(TAG, "attachSharedPreviewIfPossible warning: ${e.message}")
        }
    }

    @Synchronized
    private fun detachSharedPreviewIfAttached(camera: RtmpCamera2?) {
        val glStream = camera?.glInterface as? GlStreamInterface ?: return
        try {
            glStream.deAttachPreview()
        } catch (e: Exception) {
            Log.w(TAG, "detachSharedPreviewIfAttached warning: ${e.message}")
        }
    }

    private fun initOrientationListener() {
        try {
            orientationListener = object : OrientationEventListener(context) {
                override fun onOrientationChanged(orientation: Int) {
                    if (orientation == ORIENTATION_UNKNOWN) return
                    val deg = when ((orientation + 45) / 90 * 90 % 360) {
                        0 -> 90 // Portrait
                        90 -> 180 // Reverse landscape
                        180 -> 270 // Reverse portrait
                        270 -> 0 // Landscape
                        else -> 90
                    }
                    deviceOrientationDegrees = deg
                }
            }
            if (orientationListener?.canDetectOrientation() == true) {
                orientationListener?.enable()
            }
        } catch (e: Exception) {
            Log.w(TAG, "OrientationEventListener init ignored: ${e.message}")
        }
    }

    fun resolveDeviceRotation(
        requestedWidth: Int = currentWidth,
        requestedHeight: Int = currentHeight,
        isExplicitPortrait: Boolean? = explicitPortraitOverride
    ): Int {
        val windowManager = context.getSystemService(Context.WINDOW_SERVICE) as? WindowManager
        @Suppress("DEPRECATION")
        val displayRotation = windowManager?.defaultDisplay?.rotation ?: Surface.ROTATION_0
        val displayDegrees = when (displayRotation) {
            Surface.ROTATION_0 -> 90
            Surface.ROTATION_90 -> 0
            Surface.ROTATION_180 -> 270
            Surface.ROTATION_270 -> 180
            else -> 0
        }

        val isPortrait = when {
            isExplicitPortrait != null -> isExplicitPortrait
            requestedWidth > 0 && requestedHeight > 0 -> requestedHeight > requestedWidth
            deviceOrientationDegrees != -1 -> deviceOrientationDegrees == 90 || deviceOrientationDegrees == 270
            displayDegrees == 90 || displayDegrees == 270 -> true
            else -> false
        }

        var rotation = if (isPortrait) {
            if (deviceOrientationDegrees == 270 || displayDegrees == 270) 270 else 90
        } else {
            if (deviceOrientationDegrees == 180 || displayDegrees == 180) 180 else 0
        }

        rtmpCamera2?.let { camera ->
            if (camera.isFrontCamera) {
                rotation = (360 - rotation) % 360
            }
        }

        return rotation
    }

    @Synchronized
    private fun ensureCameraInstance(): RtmpCamera2 {
        rtmpCamera2?.let { return it }
        val instance = if (openGlView != null) {
            RtmpCamera2(openGlView, this)
        } else {
            RtmpCamera2(context, this)
        }
        instance.forceCodecType(CodecUtil.CodecType.HARDWARE, CodecUtil.CodecType.HARDWARE)
        instance.setVideoCodec(VideoCodec.H264)
        instance.setAudioCodec(AudioCodec.AAC)
        (instance.glInterface as? GlStreamInterface)?.setAspectRatioMode(AspectRatioMode.Adjust)

        // Konfiguracja bufora wyjĹ›ciowego RTMP i gniazda sieciowego (streamClient)
        try {
            instance.streamClient.resizeCache(newSize = 20)
        } catch (e: Exception) {
            Log.w(TAG, "resizeCache warning: ${e.message}")
        }
        instance.streamClient.setLogs(false)
        instance.streamClient.setReTries(5)

        // Implementacja adaptacyjnego bitrate'u (BitrateAdapter)
        bitrateAdapter = BitrateAdapter { bps ->
            rtmpCamera2?.setVideoBitrateOnFly(bps)
            Log.d(TAG, "Adaptive bitrate changed on fly: ${bps / 1000} kbps")
        }.apply {
            setMaxBitrate(currentVideoBitrate)
        }

        instance.setCameraCallbacks(object : CameraCallbacks {
            override fun onCameraChanged(facing: CameraHelper.Facing) {
                Log.d(TAG, "onCameraChanged: $facing")
                enforceFixedAeFpsRange(currentFps)
            }

            override fun onCameraError(error: String) {
                Log.e(TAG, "onCameraError: $error")
                if (!isUserStopped && (isStreamingActive || isRecordingActive || rtmpCamera2?.isStreaming == true)) {
                    reopenCameraAfterCollision()
                } else {
                    onStatusEvent?.invoke("ERROR", mapOf("error" to "BĹ‚Ä…d kamery RootEncoder: $error"))
                }
            }

            override fun onCameraOpened() {
                Log.d(TAG, "onCameraOpened -> enforcing AE FPS Range: $currentFps")
                enforceFixedAeFpsRange(currentFps)
            }

            override fun onCameraDisconnected() {
                Log.d(TAG, "onCameraDisconnected")
                if (!isUserStopped && (isStreamingActive || isRecordingActive || rtmpCamera2?.isStreaming == true)) {
                    reopenCameraAfterCollision()
                } else {
                    onStatusEvent?.invoke("ERROR", mapOf("error" to "Kamera odĹ‚Ä…czona (kolizja z innym procesem/CameraX)"))
                }
            }
        })

        rtmpCamera2 = instance
        return instance
    }

    private fun reopenCameraAfterCollision() {
        scope.launch {
            delay(350)
            val camera = rtmpCamera2 ?: return@launch
            if (isUserStopped || (!camera.isStreaming && !camera.isRecording && !isStreamingActive)) return@launch
            try {
                val baseClass = Camera2Base::class.java
                val cameraManagerField = baseClass.getDeclaredField("cameraManager").apply { isAccessible = true }
                val cameraManager = cameraManagerField.get(camera) ?: return@launch
                val openLastCameraMethod = cameraManager.javaClass.getDeclaredMethod("openLastCamera").apply { isAccessible = true }
                Log.i(TAG, "Re-opening Camera2 session after CameraX/Scanner collision...")
                openLastCameraMethod.invoke(cameraManager)
            } catch (e: Exception) {
                Log.e(TAG, "reopenCameraAfterCollision failed: ${e.message}", e)
            }
        }
    }

    @Synchronized
    fun initialize(
        width: Int = 1920,
        height: Int = 1080,
        fps: Int = 30,
        videoBitrate: Int = 6_800_000,
        audioBitrate: Int = 128_000,
        gopSeconds: Float = 2.0f,
        audioSampleRate: Int = 48_000,
        @Suppress("UNUSED_PARAMETER") audioChannels: Int = 2,
        isPortrait: Boolean? = null
    ) {
        if (isPortrait != null) {
            explicitPortraitOverride = isPortrait
        }
        val rawWidth = if (width > 0) width else 1920
        val rawHeight = if (height > 0) height else 1080
        val targetPortrait = isPortrait ?: explicitPortraitOverride ?: (rawHeight > rawWidth)
        val rotation = resolveDeviceRotation(rawWidth, rawHeight, targetPortrait)
        val portrait = (rotation == 90 || rotation == 270)

        // Landscape: 1920x1080 (16:9, rotation 0° or 180°)
        // Portrait: 1080x1920 (9:16, rotation 90° or 270°)
        val safeWidth = (if (portrait) minOf(rawWidth, rawHeight) else maxOf(rawWidth, rawHeight)) and 1.inv()
        val safeHeight = (if (portrait) maxOf(rawWidth, rawHeight) else minOf(rawWidth, rawHeight)) and 1.inv()
        val safeFps = fps.coerceIn(15, 60)
        val normalizedBitrate = normalizeBitrateBps(videoBitrate)

        val dimensionsChanged = safeWidth != currentWidth || safeHeight != currentHeight
        currentWidth = safeWidth
        currentHeight = safeHeight
        currentFps = safeFps
        currentVideoBitrate = normalizedBitrate
        currentAudioBitrate = if (audioBitrate in 1..1000) audioBitrate * 1000 else audioBitrate
        currentGopSeconds = if (gopSeconds > 0) gopSeconds else 2.0f
        currentAudioSampleRate = if (audioSampleRate > 0) audioSampleRate else 48_000
        bitrateAdapter?.setMaxBitrate(normalizedBitrate)

        if (dimensionsChanged) {
            renderer = VolleyballScoreboardBitmapRenderer(safeWidth, safeHeight)
            renderer.updateData(lastScoreboardData)
            sharedPreviewSurfaceTexture?.setDefaultBufferSize(safeWidth, safeHeight)
        }
        ensureCameraInstance()
    }

    private fun normalizeBitrateBps(bitrate: Int): Int {
        return when {
            bitrate in 500..50_000 -> bitrate * 1000 // Convert kbps (e.g. 3500-4500) to bps
            bitrate > 50_000 -> bitrate
            else -> 6_800_000
        }
    }

    /**
     * Starts hardware-encoded RTMP/RTMPS broadcast with OpenGL scoreboard filter.
     */
    fun startStream(
        rtmpUrl: String,
        streamKey: String = "",
        width: Int = currentWidth,
        height: Int = currentHeight,
        bitrate: Int = currentVideoBitrate,
        fps: Int = currentFps,
        isPortrait: Boolean? = null,
        onSuccess: () -> Unit = {},
        onError: (String) -> Unit = {}
    ) {
        isUserStopped = false
        isReconnectingNative = false
        hasTerminalError = false
        retryCount = 0
        reconnectStartedAtMs = 0L
        registerNetworkCallback()

        initialize(
            width = width,
            height = height,
            fps = fps,
            videoBitrate = bitrate,
            audioBitrate = currentAudioBitrate,
            gopSeconds = currentGopSeconds,
            audioSampleRate = currentAudioSampleRate,
            isPortrait = isPortrait
        )

        val endpoint = buildEndpointUrl(rtmpUrl, streamKey)
        if (endpoint.isEmpty()) {
            hasTerminalError = true
            val err = "Brak poprawnego adresu docelowego RTMP/RTMPS"
            onStatusEvent?.invoke("ERROR", mapOf("error" to err))
            onError(err)
            return
        }
        lastEndpointUrl = endpoint

        onStatusEvent?.invoke(
            "CONNECTING",
            mapOf(
                "details" to "Inicjalizacja MediaCodec + OpenGL (${currentWidth}x${currentHeight} @ ${currentFps}fps)...",
                "width" to currentWidth,
                "height" to currentHeight,
                "isPortrait" to (currentHeight > currentWidth)
            )
        )

        scope.launch {
            try {
                val reachableEndpoint = resolveReachableEndpointUrl(endpoint)
                lastEndpointUrl = reachableEndpoint
                executeStartStreamInternal(reachableEndpoint)
                onSuccess()
            } catch (e: Exception) {
                Log.e(TAG, "startStream failed: ${e.message}", e)
                hasTerminalError = true
                val msg = e.message ?: "Błąd uruchomienia enkodera sprzętowego RootEncoder"
                onStatusEvent?.invoke("ERROR", mapOf("error" to msg))
                onError(msg)
            }
        }
    }

    @Synchronized
    private fun executeStartStreamInternal(endpoint: String) {
        isStartingStream = true
        try {
            val camera = ensureCameraInstance()
            val isAlreadyRecording = camera.isRecording || isRecordingActive
            val isPortraitMode = currentHeight > currentWidth
            val rotation = resolveDeviceRotation(currentWidth, currentHeight, isPortraitMode)
            val baseWidth = maxOf(currentWidth, currentHeight)
            val baseHeight = minOf(currentWidth, currentHeight)
            val iFrameInterval = maxOf(1, currentGopSeconds.toInt())
            val safeW = if (baseWidth == 1920) 1920 else (baseWidth and 15.inv())
            val safeH = if (baseHeight == 1080) 1080 else (baseHeight and 15.inv())
            val safeRotation = when (rotation) {
                90, 180, 270 -> rotation
                else -> 0
            }

            if (!isAlreadyRecording) {
                detachSharedPreviewIfAttached(camera)
                if (camera.isStreaming) {
                    try {
                        camera.stopStream()
                    } catch (_: Exception) {}
                }
                if (camera.isOnPreview) {
                    try {
                        camera.stopPreview()
                    } catch (_: Exception) {}
                }
                try {
                    camera.resetVideoEncoder()
                } catch (_: Exception) {}

                camera.forceCodecType(CodecUtil.CodecType.HARDWARE, CodecUtil.CodecType.HARDWARE)
                camera.setVideoCodec(VideoCodec.H264)
                camera.setAudioCodec(AudioCodec.AAC)
                (camera.glInterface as? GlStreamInterface)?.let { glStream ->
                    glStream.setAspectRatioMode(AspectRatioMode.Adjust)
                    glStream.setIsPortrait(isPortraitMode)
                }

                // Przygotowanie enkodera wideo (AVCProfileHigh -> Main -> Baseline -> Default)
                val videoPrepared = prepareVideoEncoderWithZeroLatency(camera, baseWidth, baseHeight, safeRotation)

                if (!videoPrepared) {
                    throw IllegalStateException("Sprzętowy enkoder MediaCodec H.264 odrzucił konfigurację ${currentWidth}x${currentHeight}@${currentFps}fps (rot=$rotation)")
                }

                // AAC 128 kbps, 48000 Hz stereo from device microphone (fallback to 44100 Hz / mono if needed)
                val audioPrepared = prepareAudioWithFallback(camera)
                val hasAudioPerm = context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) ==
                    android.content.pm.PackageManager.PERMISSION_GRANTED
                Log.i(TAG, "Audio preparation: prepared=$audioPrepared, hasRecordAudioPerm=$hasAudioPerm, isAudioMuted=$isAudioMuted")
                if (!audioPrepared) {
                    Log.w(TAG, "Hardware AAC audio preparation returned false; proceeding with video stream")
                }
                applyAudioMuteState(camera)

                // Nie dławimy programowo klatek przez FpsLimiter; kamera utrzymuje stały AE FPS Range
                camera.forceFpsLimit(false)

                // Start physical camera preview session before attaching GL preview/scoreboard filters and starting RTMP stream
                val facing = camera.cameraFacing
                if (!camera.isOnPreview) {
                    try {
                        camera.startPreview(facing, baseWidth, baseHeight, currentFps, rotation)
                    } catch (e: Exception) {
                        Log.w(TAG, "startPreview warning: ${e.message}")
                    }
                }

                // Enforce constant AE FPS Range (e.g. [30, 30] or [60, 60]) preventing indoor light frame-drops
                enforceFixedAeFpsRange(currentFps)
            }

            // Konfiguracja bufora wyjściowego RTMP i gniazda sieciowego (streamClient)
            try {
                camera.streamClient.clearCache()
                camera.streamClient.resizeCache(newSize = 60)
            } catch (_: Exception) {}
            camera.streamClient.setLogs(false)
            camera.streamClient.setReTries(2)

            bitrateAdapter?.setMaxBitrate(currentVideoBitrate)
            bitrateAdapter?.reset()

            try {
                camera.startStream(endpoint)
                applyAudioMuteState(camera)
            } catch (e: Exception) {
                Log.w(TAG, "startStream threw exception (${e.message}); attempting fallback with default H.264 profile")
                if (!isAlreadyRecording) {
                    try {
                        camera.resetVideoEncoder()
                    } catch (_: Exception) {}
                    val fallbackPrepared = camera.prepareVideo(
                        safeW,
                        safeH,
                        currentFps,
                        currentVideoBitrate,
                        iFrameInterval,
                        safeRotation
                    )
                    if (!fallbackPrepared) {
                        throw e
                    }
                    val audioFallbackPrepared = prepareAudioWithFallback(camera)
                    if (!audioFallbackPrepared) {
                        Log.w(TAG, "Audio fallback prepareAudio returned false")
                    }
                    applyAudioMuteState(camera)
                    camera.startStream(endpoint)
                    applyAudioMuteState(camera)
                } else {
                    throw e
                }
            }

            if (!isAlreadyRecording) {
                // Attach shared SurfaceTexture preview & OpenGL scoreboard filter AFTER startStream initializes GlStreamInterface
                attachSharedPreviewIfPossible(camera)
                attachAndRefreshScoreboardFilter(camera)
            }
            if (kotlin.math.abs(currentZoomLevel - 1.0f) > 0.01f) {
                applyZoom(camera, currentZoomLevel)
            }

            Log.i(
                TAG,
                "RootEncoder hardware stream started: ${currentWidth}x${currentHeight}@${currentFps}fps (rot=$rotation), " +
                    "bitrate=${currentVideoBitrate / 1000}kbps, anchor=$currentAnchorPosition"
            )
        } finally {
            isStartingStream = false
        }
    }

    /**
     * Bezpieczna rekonfiguracja parametrĂłw wideo i klatkaĹĽu FPS (30 <-> 60 fps):
     * 1. Zabezpiecza przed deadlockiem bufora OpenGL / SurfaceTexture (odpiÄ™cie powierzchni podglÄ…du).
     * 2. Zatrzymuje aktywny strumieĹ„ i podglÄ…d kamery (reset sesji CaptureSession).
     * 3. Resetuje enkoder sprzÄ™towy (resetVideoEncoder).
     * 4. Przygotowuje nowy enkoder z zadanym klatkaĹĽem i profilem bitrate.
     * 5. Wymusza staĹ‚y limit FPS (forceFpsLimit) oraz staĹ‚y zakres AE FPS range [fps, fps] w Camera2.
     * 6. Wznawia podglÄ…d kamery (startPreview) i podĹ‚Ä…cza powierzchniÄ™ podglÄ…du (attachSharedPreview).
     * 7. JeĹ›li transmisja byĹ‚a aktywna, wznawia nadawanie RTMP (startStream).
     */
    @Synchronized
    fun reconfigureStream(
        width: Int? = null,
        height: Int? = null,
        fps: Int? = null,
        bitrate: Int? = null,
        isPortrait: Boolean? = null
    ): Boolean {
        isReconfiguring = true
        try {
            val targetWidth = width ?: currentWidth
            val targetHeight = height ?: currentHeight
            val targetFps = (fps ?: currentFps).coerceIn(15, 60)
            val targetBitrate = if (bitrate != null) normalizeBitrateBps(bitrate) else currentVideoBitrate
            val effectivePortrait = isPortrait ?: (targetHeight > targetWidth)

            Log.i(TAG, "reconfigureStream requested: ${targetWidth}x${targetHeight}@${targetFps}fps, bitrate=$targetBitrate bps")

            val camera = ensureCameraInstance()
            val wasStreaming = camera.isStreaming
            val wasRecording = camera.isRecording || isRecordingActive
            val recordingPath = currentRecordPath
            val endpoint = lastEndpointUrl

            // 0. Zabezpieczenie: jeĹ›li trwa nagrywanie MP4, bezpiecznie domknij segment przed zmianÄ… konfiguracji enkodera
            if (wasRecording) {
                Log.i(TAG, "reconfigureStream: safely finalizing active MP4 recording before encoder reset")
                try {
                    camera.stopRecord()
                } catch (e: Exception) {
                    Log.w(TAG, "stopRecord during reconfigure warning: ${e.message}")
                }
                isRecordingActive = false
                currentRecordPath = null
                onStatusEvent?.invoke(
                    "RECORDING_SEGMENT_COMPLETED",
                    mapOf("path" to (recordingPath ?: ""), "reason" to "reconfigureStream")
                )
            }

            // 1. OdpiÄ™cie bufora podglÄ…du, by uniknÄ…Ä‡ BufferQueue abandoned / deadlocka
            detachSharedPreviewIfAttached(camera)

            // 2. Bezpieczne zatrzymanie strumienia
            if (camera.isStreaming) {
                try {
                    camera.stopStream()
                } catch (e: Exception) {
                    Log.w(TAG, "stopStream during reconfigure warning: ${e.message}")
                }
            }

            // 3. Bezpieczne zatrzymanie podglÄ…du kamery (zamkniÄ™cie CaptureSession)
            if (camera.isOnPreview) {
                try {
                    camera.stopPreview()
                } catch (e: Exception) {
                    Log.w(TAG, "stopPreview during reconfigure warning: ${e.message}")
                }
            }

            // 4. Zwolnienie i reset enkodera wideo
            try {
                camera.resetVideoEncoder()
            } catch (e: Exception) {
                Log.w(TAG, "resetVideoEncoder warning: ${e.message}")
            }

            // 5. Aktualizacja konfiguracji
            initialize(
                width = targetWidth,
                height = targetHeight,
                fps = targetFps,
                videoBitrate = targetBitrate,
                audioBitrate = currentAudioBitrate,
                gopSeconds = currentGopSeconds,
                audioSampleRate = currentAudioSampleRate,
                isPortrait = effectivePortrait
            )

            try {
                camera.streamClient.resizeCache(newSize = 60)
            } catch (_: Exception) {}
            camera.streamClient.setLogs(false)
            camera.streamClient.setReTries(2)

            bitrateAdapter?.setMaxBitrate(targetBitrate)
            bitrateAdapter?.reset()

            val isPortraitMode = (currentHeight > currentWidth)
            val rotation = resolveDeviceRotation(currentWidth, currentHeight, isPortraitMode)
            val baseWidth = maxOf(currentWidth, currentHeight)
            val baseHeight = minOf(currentWidth, currentHeight)

            // 6. Ponowne przygotowanie enkodera wideo w trybie Zero-Latency (Baseline / no B-frames, CBR, krĂłtki GOP 1-2s)
            val videoPrepared = prepareVideoEncoderWithZeroLatency(camera, baseWidth, baseHeight, rotation)

            if (!videoPrepared) {
                Log.e(TAG, "reconfigureStream: prepareVideo failed for ${currentWidth}x${currentHeight}@${currentFps}fps")
                return false
            }

            // 7. ZAWSZE przygotuj enkoder audio AAC przed ewentualnym startStream
            // Zapobiega: IllegalStateException: AudioEncoder not prepared yet. You must call prepare method before start it
            val audioPrepared = prepareAudioWithFallback(camera)
            if (!audioPrepared) {
                Log.w(TAG, "reconfigureStream: prepareAudio returned false")
            }
            applyAudioMuteState(camera)

            // Nie dławimy programowo klatek przez FpsLimiter; kamera utrzymuje stały AE FPS Range
            camera.forceFpsLimit(false)

            // 8. Ponowne otwarcie sesji kamery (startPreview)
            try {
                val facing = camera.cameraFacing
                camera.startPreview(facing, baseWidth, baseHeight, currentFps, rotation)
            } catch (e: Exception) {
                Log.e(TAG, "reconfigureStream: startPreview failed: ${e.message}", e)
            }

            // 9. Wymuszenie staĹ‚ego zakresu AE FPS w Camera2 (np. [30, 30] lub [60, 60])
            enforceFixedAeFpsRange(currentFps)

            // 10. JeĹ›li transmisja byĹ‚a aktywna, wznĂłw nadawanie RTMP (uruchamia GlStreamInterface)
            if (wasStreaming && !endpoint.isNullOrEmpty()) {
                try {
                    camera.startStream(endpoint)
                    isStreamingActive = true
                    startKeyframeTimer()
                } catch (e: Exception) {
                    Log.e(TAG, "reconfigureStream: restart stream failed: ${e.message}", e)
                }
            }

            // 11. Ponowne podpiÄ™cie powierzchni podglÄ…du (SurfaceTexture) i filtru scoreboardu po starcie GL
            attachSharedPreviewIfPossible(camera)
            attachAndRefreshScoreboardFilter(camera)

            Log.i(TAG, "reconfigureStream completed successfully: ${currentWidth}x${currentHeight}@${currentFps}fps")
            onStatusEvent?.invoke(
                "BITRATE_UPDATE",
                mapOf(
                    "fps" to currentFps,
                    "bitrate" to currentVideoBitrate,
                    "width" to currentWidth,
                    "height" to currentHeight
                )
            )
            return true
        } finally {
            isReconfiguring = false
        }
    }

    fun reconfigureFps(newFps: Int): Boolean {
        return reconfigureStream(fps = newFps)
    }

    /**
     * Przygotowuje enkoder wideo z preferencją profilu AVCProfileHigh (standard transmisji sportowych / YouTube Live).
     * W przypadku braku sprzętowej obsługi profilu High na danym urządzeniu, wykonuje automatyczny
     * kaskadowy fallback do AVCProfileMain, a ostatecznie do AVCProfileBaseline lub domyślnej konfiguracji MediaCodec.
     */
    private fun prepareVideoEncoderWithZeroLatency(
        camera: RtmpCamera2,
        baseWidth: Int,
        baseHeight: Int,
        rotation: Int
    ): Boolean {
        val iFrameInterval = maxOf(1, currentGopSeconds.toInt())
        val targetLevel = if (currentFps >= 60) {
            MediaCodecInfo.CodecProfileLevel.AVCLevel42
        } else {
            MediaCodecInfo.CodecProfileLevel.AVCLevel4
        }
        val rawW = maxOf(if (baseWidth > 0) baseWidth else 1280, if (baseHeight > 0) baseHeight else 720)
        val rawH = minOf(if (baseWidth > 0) baseWidth else 1280, if (baseHeight > 0) baseHeight else 720)
        // Zachowaj pełne 1920x1080 (bez obcinania 1080 -> 1072) lub wyrównaj do makrobloków 16 (np. 1280x720)
        val safeW = if (rawW == 1920) 1920 else (rawW and 15.inv())
        val safeH = if (rawH == 1080) 1080 else (rawH and 15.inv())
        val safeRotation = when (rotation) {
            90, 180, 270 -> rotation
            else -> 0
        }

        // KROK 1: AVCProfileHigh (CABAC, optymalne dla transmisji sportowej / YouTube Live / wysokiej ostrości)
        val highPrepared = camera.prepareVideo(
            safeW,
            safeH,
            currentFps,
            currentVideoBitrate,
            iFrameInterval,
            safeRotation,
            MediaCodecInfo.CodecProfileLevel.AVCProfileHigh,
            targetLevel
        ) || camera.prepareVideo(
            safeW,
            safeH,
            currentFps,
            currentVideoBitrate,
            iFrameInterval,
            safeRotation,
            MediaCodecInfo.CodecProfileLevel.AVCProfileHigh,
            MediaCodecInfo.CodecProfileLevel.AVCLevel4
        )
        if (highPrepared) {
            Log.i(TAG, "Hardware H.264 encoder initialized with AVCProfileHigh ($safeW x $safeH @ $currentFps fps, GOP=${iFrameInterval}s)")
            return true
        }

        // KROK 2: AVCProfileMain (CABAC, wysoka jakość, szeroka kompatybilność)
        val mainPrepared = camera.prepareVideo(
            safeW,
            safeH,
            currentFps,
            currentVideoBitrate,
            iFrameInterval,
            safeRotation,
            MediaCodecInfo.CodecProfileLevel.AVCProfileMain,
            targetLevel
        ) || camera.prepareVideo(
            safeW,
            safeH,
            currentFps,
            currentVideoBitrate,
            iFrameInterval,
            safeRotation,
            MediaCodecInfo.CodecProfileLevel.AVCProfileMain,
            MediaCodecInfo.CodecProfileLevel.AVCLevel4
        )
        if (mainPrepared) {
            Log.i(TAG, "Hardware H.264 encoder initialized with AVCProfileMain ($safeW x $safeH @ $currentFps fps, GOP=${iFrameInterval}s)")
            return true
        }

        // KROK 3: AVCProfileBaseline (Fallback dla starszych lub ograniczonych układów MediaCodec)
        val baselinePrepared = camera.prepareVideo(
            safeW,
            safeH,
            currentFps,
            currentVideoBitrate,
            iFrameInterval,
            safeRotation,
            MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline,
            targetLevel
        ) || camera.prepareVideo(
            safeW,
            safeH,
            currentFps,
            currentVideoBitrate,
            iFrameInterval,
            safeRotation,
            MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline,
            MediaCodecInfo.CodecProfileLevel.AVCLevel31
        )
        if (baselinePrepared) {
            Log.i(TAG, "Hardware H.264 encoder initialized with AVCProfileBaseline ($safeW x $safeH @ $currentFps fps, GOP=${iFrameInterval}s)")
            return true
        }

        // KROK 4: Ostateczny fallback z domyślnym profilem biblioteki RootEncoder
        val defaultPrepared = camera.prepareVideo(
            safeW,
            safeH,
            currentFps,
            currentVideoBitrate,
            iFrameInterval,
            safeRotation
        )
        if (defaultPrepared) {
            Log.i(TAG, "Hardware H.264 encoder initialized with default profile ($safeW x $safeH @ $currentFps fps, GOP=${iFrameInterval}s)")
        }
        return defaultPrepared
    }

    /**
     * Wymusza staĹ‚y zakres FPS (np. [30, 30] lub [60, 60]) w Camera2 (CONTROL_AE_TARGET_FPS_RANGE).
     * Zapobiega klatkowaniu i gubieniu klatek w sĹ‚abszym oĹ›wietleniu hali sportowej,
     * w ktĂłrym auto-ekspozycja domyĹ›lnie obniĹĽa klatkaĹĽ do np. 10-15 fps.
     * Wykonywane asynchronicznie z pÄ™tlÄ… retry oczekujÄ…cÄ… na gotowoĹ›Ä‡ asynchronicznej sesji CameraCaptureSession.
     */
    private suspend fun withActiveCamera2Request(
        maxAttempts: Int = 15,
        block: (CaptureRequest.Builder, CameraCaptureSession, Handler?, CameraCaptureSession.CaptureCallback?, CameraCharacteristics?) -> Unit
    ): Boolean {
        val camera = rtmpCamera2 ?: return false
        val baseClass = Camera2Base::class.java
        val cameraManagerField = baseClass.getDeclaredField("cameraManager").apply { isAccessible = true }
        val cameraManager = cameraManagerField.get(camera) ?: return false

        val mgrClass = cameraManager.javaClass
        val builderField = mgrClass.getDeclaredField("builderInputSurface").apply { isAccessible = true }
        val sessionField = mgrClass.getDeclaredField("cameraCaptureSession").apply { isAccessible = true }
        val handlerField = mgrClass.getDeclaredField("cameraHandler").apply { isAccessible = true }
        val cbField = mgrClass.getDeclaredField("cb").apply { isAccessible = true }

        var chars: CameraCharacteristics? = null
        try {
            val sysMgr = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
            val camId = camera.currentCameraId
            if (sysMgr != null && camId != null) {
                chars = sysMgr.getCameraCharacteristics(camId)
            }
        } catch (_: Exception) {}

        var attempts = 0
        while (attempts < maxAttempts) {
            val builder = builderField.get(cameraManager) as? CaptureRequest.Builder
            val session = sessionField.get(cameraManager) as? CameraCaptureSession
            val handler = handlerField.get(cameraManager) as? Handler
            val cb = cbField.get(cameraManager) as? CameraCaptureSession.CaptureCallback
            if (builder != null && session != null) {
                try {
                    block(builder, session, handler, cb, chars)
                    session.setRepeatingRequest(builder.build(), cb, handler)
                    return true
                } catch (e: Exception) {
                    Log.w(TAG, "withActiveCamera2Request attempt $attempts failed: ${e.message}")
                }
            }
            delay(50)
            attempts++
        }
        return false
    }

    private fun applyCamera2SettingsToBuilder(
        builder: CaptureRequest.Builder,
        chars: CameraCharacteristics?
    ) {
        // Video stabilization (EIS / OIS)
        try {
            if (isStabilizationEnabled) {
                val eisModes = chars?.get(CameraCharacteristics.CONTROL_AVAILABLE_VIDEO_STABILIZATION_MODES)
                if (eisModes != null && eisModes.contains(CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_ON)) {
                    builder.set(
                        CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE,
                        CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_ON
                    )
                }
                val oisModes = chars?.get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION)
                if (oisModes != null && oisModes.contains(CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_ON)) {
                    builder.set(
                        CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE,
                        CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_ON
                    )
                }
            } else {
                builder.set(
                    CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE,
                    CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_OFF
                )
                builder.set(
                    CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE,
                    CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_OFF
                )
            }
        } catch (_: Exception) {}

        // Exposure compensation
        try {
            val range = chars?.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
            val clamped = if (range != null) {
                exposureCompensationSteps.coerceIn(range.lower, range.upper)
            } else {
                exposureCompensationSteps
            }
            builder.set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, clamped)
        } catch (_: Exception) {}

        // Exposure lock
        try {
            builder.set(CaptureRequest.CONTROL_AE_LOCK, isExposureLocked)
        } catch (_: Exception) {}

        // Focus mode / lock
        try {
            builder.set(
                CaptureRequest.CONTROL_AF_MODE,
                if (isFocusLocked) {
                    CaptureRequest.CONTROL_AF_MODE_OFF
                } else {
                    CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO
                }
            )
        } catch (_: Exception) {}
    }

    private fun enforceFixedAeFpsRange(targetFps: Int) {
        aeFpsJob?.cancel()
        aeFpsJob = scope.launch {
            try {
                val camera = rtmpCamera2 ?: return@launch
                val supportedFpsList = camera.supportedFps ?: emptyList()
                if (supportedFpsList.isEmpty()) {
                    Log.w(TAG, "enforceFixedAeFpsRange: supportedFps list is empty")
                    return@launch
                }

                val is1000Scale = supportedFpsList.any { it.upper > 1000 }
                val scaledTarget = if (is1000Scale) targetFps * 1000 else targetFps

                var bestRange: Range<Int>? = null

                // 1. Priorytet: idealnie staĹ‚y zakres [targetFps, targetFps]
                for (r in supportedFpsList) {
                    if (r.upper == scaledTarget && r.lower == scaledTarget) {
                        bestRange = r
                        break
                    }
                }

                // 2. JeĹ›li brak idealnego, wybierz zakres o gĂłrnym limicie targetFps z najwyĹĽszym dolnym limitem
                if (bestRange == null) {
                    for (r in supportedFpsList) {
                        if (r.upper == scaledTarget) {
                            if (bestRange == null || r.lower > bestRange.lower) {
                                bestRange = r
                            }
                        }
                    }
                }

                // 3. Fallback: najwÄ™ĹĽszy zakres zawierajÄ…cy targetFps
                if (bestRange == null) {
                    var minDiff = Int.MAX_VALUE
                    for (r in supportedFpsList) {
                        if (r.lower <= scaledTarget && r.upper >= scaledTarget) {
                            val diff = (scaledTarget - r.lower) + (r.upper - scaledTarget)
                            if (diff < minDiff) {
                                minDiff = diff
                                bestRange = r
                            }
                        }
                    }
                }

                if (bestRange == null) {
                    Log.w(TAG, "enforceFixedAeFpsRange: no suitable AE range found for targetFps=$targetFps")
                    return@launch
                }

                Log.i(TAG, "Target AE FPS Range: $bestRange for targetFps=$targetFps (is1000Scale=$is1000Scale)")

                val baseClass = Camera2Base::class.java
                val cameraManagerField = baseClass.getDeclaredField("cameraManager").apply { isAccessible = true }
                val cameraManager = cameraManagerField.get(camera) ?: return@launch

                val mgrClass = cameraManager.javaClass
                val builderField = mgrClass.getDeclaredField("builderInputSurface").apply { isAccessible = true }
                val sessionField = mgrClass.getDeclaredField("cameraCaptureSession").apply { isAccessible = true }
                val handlerField = mgrClass.getDeclaredField("cameraHandler").apply { isAccessible = true }
                val cbField = mgrClass.getDeclaredField("cb").apply { isAccessible = true }

                // PÄ™tla retry: oczekujemy aĹĽ asynchroniczna sesja CameraCaptureSession zostanie skompletowana (do 2.5s)
                var attempts = 0
                while (attempts < 50) {
                    val builder = builderField.get(cameraManager) as? CaptureRequest.Builder
                    val session = sessionField.get(cameraManager) as? CameraCaptureSession
                    val handler = handlerField.get(cameraManager) as? Handler
                    val cb = cbField.get(cameraManager) as? CameraCaptureSession.CaptureCallback

                    if (builder != null && session != null) {
                        try {
                            builder.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, bestRange)
                            val sysMgr = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
                            val camId = camera.currentCameraId
                            val chars = if (sysMgr != null && camId != null) {
                                try { sysMgr.getCameraCharacteristics(camId) } catch (_: Exception) { null }
                            } else null
                            applyCamera2SettingsToBuilder(builder, chars)
                            session.setRepeatingRequest(builder.build(), cb, handler)
                            Log.i(TAG, "Successfully locked Camera2 to fixed AE FPS Range: $bestRange on attempt $attempts")
                            return@launch
                        } catch (e: Exception) {
                            Log.w(TAG, "setRepeatingRequest failed on attempt $attempts: ${e.message}")
                        }
                    }
                    delay(50)
                    attempts++
                }
                Log.w(TAG, "enforceFixedAeFpsRange timed out waiting for active CameraCaptureSession")
            } catch (e: Exception) {
                Log.w(TAG, "enforceFixedAeFpsRange ignored: ${e.message}")
            }
        }
    }

    @Synchronized
    private fun attachAndRefreshScoreboardFilter(camera: RtmpCamera2) {
        val filter = ImageObjectFilterRender()
        scoreboardFilter = filter
        camera.glInterface.setFilter(filter)

        val snapshot = renderer.forceRenderAndSnapshot()
        filter.setImage(snapshot)
        applyAnchorPositionAndScale(filter, currentAnchorPosition)
    }

    private var lastScoreboardUploadNs = 0L
    private val MIN_CLOCK_UPLOAD_INTERVAL_NS = 500_000_000L // Max 2x/s dla zegara, zapobiega przeciÄ…ĹĽeniu OpenGL
    private var lastOverlayBitmapHash = 0
    private var lastOverlayUploadNs = 0L

    /**
     * Updates scoreboard data and refreshes the OpenGL texture ONLY when score data
     * or the 1-second match clock actually changed.
     */
    @Synchronized
    fun updateScoreboard(data: VolleyballScoreboardData) {
        val resolvedAnchor = if (data.anchorPosition.isNotBlank()) data.anchorPosition else currentAnchorPosition
        val anchorChanged = resolvedAnchor != currentAnchorPosition
        if (anchorChanged) {
            currentAnchorPosition = resolvedAnchor
        }

        val resolvedStyle = if (data.style.isNotBlank()) data.style else currentScoreboardStyle
        val styleChanged = resolvedStyle != currentScoreboardStyle
        if (styleChanged) {
            currentScoreboardStyle = resolvedStyle
        }

        val resolvedClock = if (data.matchClock.isNotBlank()) data.matchClock else lastScoreboardData.matchClock
        val scoreChanged = data.scoreA != lastScoreboardData.scoreA ||
                           data.scoreB != lastScoreboardData.scoreB ||
                           data.setsA != lastScoreboardData.setsA ||
                           data.setsB != lastScoreboardData.setsB ||
                           data.servingTeam != lastScoreboardData.servingTeam ||
                           data.eventTag != lastScoreboardData.eventTag ||
                           data.toastMessage != lastScoreboardData.toastMessage ||
                           data.teamA != lastScoreboardData.teamA ||
                           data.teamB != lastScoreboardData.teamB ||
                           data.colorA != lastScoreboardData.colorA ||
                           data.colorB != lastScoreboardData.colorB

        val clockChanged = resolvedClock != lastScoreboardData.matchClock
        val showMatchClockChanged = data.showMatchClock != lastScoreboardData.showMatchClock

        val normalizedData = data.copy(
            anchorPosition = currentAnchorPosition,
            style = currentScoreboardStyle,
            matchClock = resolvedClock
        )
        lastScoreboardData = normalizedData
        renderer.updateData(normalizedData)

        val filter = scoreboardFilter ?: return

        // Jeśli zmieniły się punkty, sety, serwujący, styl, widoczność zegara lub 1-sekundowy zegar meczowy,
        // renderujemy i wrzucamy do OpenGL natychmiast, aby uniknąć pominiętych sekund i nienaturalnego rytmu.
        val now = System.nanoTime()
        val shouldUpload = scoreChanged || styleChanged || clockChanged || showMatchClockChanged

        if (shouldUpload) {
            val dirtySnapshot = if (styleChanged) renderer.forceRenderAndSnapshot() else renderer.renderAndSnapshotIfDirty()
            if (dirtySnapshot != null) {
                lastScoreboardUploadNs = now
                filter.setImage(dirtySnapshot)
                applyAnchorPositionAndScale(filter, currentAnchorPosition)
            }
        } else if (anchorChanged) {
            applyAnchorPositionAndScale(filter, currentAnchorPosition)
        }
    }

    /**
     * Dynamically updates the scoreboard theme style and refreshes the OpenGL texture in-flight
     * without interrupting RTMP streaming.
     */
    @Synchronized
    fun setScoreboardStyle(style: String) {
        val cleanStyle = style.trim().ifEmpty { "tvProBroadcast" }
        if (cleanStyle != currentScoreboardStyle) {
            currentScoreboardStyle = cleanStyle
            lastScoreboardData = lastScoreboardData.copy(style = cleanStyle)
            renderer.updateData(lastScoreboardData)
            scoreboardFilter?.let { filter ->
                val snapshot = renderer.forceRenderAndSnapshot()
                filter.setImage(snapshot)
                applyAnchorPositionAndScale(filter, currentAnchorPosition)
            }
        }
    }

    /**
     * Sets one of the 6 scoreboard anchor positions (2 rows x 3 columns) in OpenGL space
     * with ~3% TV safe margins without re-rendering the bitmap.
     */
    @Synchronized
    fun setScoreboardPosition(position: String) {
        val cleanPos = position.trim().ifEmpty { "topLeft" }
        if (cleanPos != currentAnchorPosition) {
            currentAnchorPosition = cleanPos
            lastScoreboardData = lastScoreboardData.copy(anchorPosition = cleanPos)
        }
        scoreboardFilter?.let { filter ->
            applyAnchorPositionAndScale(filter, currentAnchorPosition)
        }
    }

    @Synchronized
    fun setOverlayVisibility(visible: Boolean) {
        if (isOverlayVisible != visible) {
            isOverlayVisible = visible
            scoreboardFilter?.let { filter ->
                applyAnchorPositionAndScale(filter, currentAnchorPosition)
            }
        }
    }

    @Synchronized
    fun setOverlayScale(scale: Float) {
        val clamped = scale.coerceIn(0.5f, 1.8f)
        if (overlayScaleFactor != clamped) {
            overlayScaleFactor = clamped
            scoreboardFilter?.let { filter ->
                applyAnchorPositionAndScale(filter, currentAnchorPosition)
            }
        }
    }

    @Synchronized
    fun setAudioMuted(muted: Boolean) {
        isAudioMuted = muted
        rtmpCamera2?.let { applyAudioMuteState(it) }
    }

    private fun prepareAudioWithFallback(camera: RtmpCamera2): Boolean {
        return camera.prepareAudio(currentAudioBitrate, currentAudioSampleRate, true, false, false) ||
            camera.prepareAudio(128_000, 44_100, true, false, false) ||
            camera.prepareAudio(currentAudioBitrate, currentAudioSampleRate, false, false, false) ||
            camera.prepareAudio(128_000, 44_100, false, false, false)
    }

    private fun applyAudioMuteState(camera: RtmpCamera2) {
        try {
            if (isAudioMuted) {
                camera.disableAudio()
            } else {
                camera.enableAudio()
            }
            Log.d(TAG, "applyAudioMuteState: isAudioMuted=$isAudioMuted")
        } catch (e: Exception) {
            Log.w(TAG, "applyAudioMuteState warning: ${e.message}")
        }
    }

    /**
     * Calculates OpenGL percentage scale and position (0..100%) for the 6 anchor points:
     * topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight.
     * Scale and position are relative to the active video stream canvas (W_stream x H_stream).
     * Note: setScale() MUST be called before setPosition() in RootEncoder's Sprite.
     */
    private fun applyAnchorPositionAndScale(
        filter: ImageObjectFilterRender,
        anchor: String,
        customWidth: Int = renderer.overlayWidth,
        customHeight: Int = renderer.overlayHeight
    ) {
        if (!isOverlayVisible) {
            filter.setScale(0.01f, 0.01f)
            filter.setPosition(200f, 200f)
            return
        }
        val frameW = currentWidth.coerceAtLeast(1).toFloat()
        val frameH = currentHeight.coerceAtLeast(1).toFloat()
        val isPortrait = frameH > frameW

        val marginX = if (isPortrait) 3.5f else SAFE_MARGIN_X_PERCENT
        val marginY = SAFE_MARGIN_Y_PERCENT

        val factor = overlayScaleFactor.coerceIn(0.5f, 1.8f)
        val scaleX = (((customWidth.toFloat() / frameW) * 100f) * factor).coerceIn(5f, 95f)
        val scaleY = (((customHeight.toFloat() / frameH) * 100f) * factor).coerceIn(4f, 65f)

        // 1. Scale first (Sprite.scale adjusts existing translation)
        filter.setScale(scaleX, scaleY)

        // 2. Position in OpenGL screen percentage (0..100) with safe margins
        val posX: Float
        val posY: Float
        when (anchor) {
            "topCenter" -> {
                posX = (100f - scaleX) / 2f
                posY = marginY
            }
            "topRight" -> {
                posX = 100f - scaleX - marginX
                posY = marginY
            }
            "bottomLeft" -> {
                posX = marginX
                posY = 100f - scaleY - marginY
            }
            "bottomCenter" -> {
                posX = (100f - scaleX) / 2f
                posY = 100f - scaleY - marginY
            }
            "bottomRight" -> {
                posX = 100f - scaleX - marginX
                posY = 100f - scaleY - marginY
            }
            else -> { // "topLeft"
                posX = marginX
                posY = marginY
            }
        }
        filter.setPosition(posX, posY)
    }

    /**
     * Dynamically updates stream orientation & scoreboard geometry when rotating device.
     */
    @Synchronized
    fun updateOrientation(isPortrait: Boolean) {
        explicitPortraitOverride = isPortrait
        val newW = if (isPortrait) minOf(currentWidth, currentHeight) else maxOf(currentWidth, currentHeight)
        val newH = if (isPortrait) maxOf(currentWidth, currentHeight) else minOf(currentWidth, currentHeight)
        val rotation = resolveDeviceRotation(newW, newH, isPortrait)
        val cameraOrientation = if (rotation == 0) 270 else rotation - 90
        (rtmpCamera2?.glInterface as? GlStreamInterface)?.let { glStream ->
            glStream.setCameraOrientation(cameraOrientation)
            glStream.setAspectRatioMode(AspectRatioMode.Adjust)
            glStream.setIsPortrait(isPortrait)
            glStream.setPreviewResolution(newW, newH)
        }
        if (newW != currentWidth || newH != currentHeight) {
            currentWidth = newW
            currentHeight = newH
            renderer = VolleyballScoreboardBitmapRenderer(currentWidth, currentHeight)
            renderer.updateData(lastScoreboardData)
            sharedPreviewSurfaceTexture?.setDefaultBufferSize(currentWidth, currentHeight)
            scoreboardFilter?.let { filter ->
                val snapshot = renderer.forceRenderAndSnapshot()
                filter.setImage(snapshot)
                applyAnchorPositionAndScale(filter, currentAnchorPosition)
            }
        }
    }

    @Synchronized
    fun updateScoreboardOverlayBitmap(bytes: ByteArray, width: Int, height: Int, anchor: String = currentAnchorPosition) {
        if (anchor.isNotBlank()) {
            currentAnchorPosition = anchor
        }
        val filter = scoreboardFilter ?: return
        val now = System.nanoTime()
        val bytesHash = bytes.contentHashCode()
        // Throttling: unikamy wielokrotnego wysyĹ‚ania identycznej bitmapy w odstÄ™pie mniejszym niĹĽ 250ms
        if (bytesHash == lastOverlayBitmapHash && (now - lastOverlayUploadNs < 250_000_000L)) {
            return
        }
        lastOverlayBitmapHash = bytesHash
        lastOverlayUploadNs = now

        try {
            val opts = BitmapFactory.Options().apply {
                inPreferredConfig = android.graphics.Bitmap.Config.ARGB_8888
            }
            val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) ?: return
            filter.setImage(bmp)
            val w = if (width > 0) maxOf(width, renderer.overlayWidth) else maxOf(bmp.width, renderer.overlayWidth)
            val h = if (height > 0) maxOf(height, renderer.overlayHeight) else maxOf(bmp.height, renderer.overlayHeight)
            applyAnchorPositionAndScale(filter, currentAnchorPosition, w, h)
        } catch (e: Exception) {
            Log.w(TAG, "updateScoreboardOverlayBitmap decode warning: ${e.message}")
        }
    }

    /**
     * Starts hardware MP4 recording using RootEncoder's RecordController.
     * Single-Encode, Dual-Mux: shares the single running MediaCodec encoder
     * and OpenGL scoreboard overlay with RTMP stream with zero duplicate CPU/GPU load.
     */
    fun startRecord(
        filePath: String,
        width: Int? = null,
        height: Int? = null,
        fps: Int? = null,
        bitrate: Int? = null,
        isPortrait: Boolean? = null,
        burnScoreboard: Boolean = true,
        onSuccess: () -> Unit = {},
        onError: (String) -> Unit = {}
    ) {
        scope.launch {
            try {
                executeStartRecordInternal(
                    filePath = filePath,
                    width = width,
                    height = height,
                    fps = fps,
                    bitrate = bitrate,
                    isPortrait = isPortrait,
                    burnScoreboard = burnScoreboard
                )
                onSuccess()
            } catch (e: Exception) {
                Log.e(TAG, "startRecord failed: ${e.message}", e)
                val msg = e.message ?: "Błąd uruchomienia nagrywania lokalnego MP4"
                onStatusEvent?.invoke("ERROR", mapOf("error" to msg))
                onError(msg)
            }
        }
    }

    @Synchronized
    private fun executeStartRecordInternal(
        filePath: String,
        width: Int? = null,
        height: Int? = null,
        fps: Int? = null,
        bitrate: Int? = null,
        isPortrait: Boolean? = null,
        burnScoreboard: Boolean = true
    ) {
        val camera = ensureCameraInstance()
        val isAlreadyStreaming = camera.isStreaming || isStreamingActive
        burnScoreboardOnRecord = burnScoreboard

        if (!isAlreadyStreaming) {
            if (width != null && height != null) {
                val portraitFlag = isPortrait ?: (height > width)
                explicitPortraitOverride = isPortrait
                val longSide = maxOf(width, height)
                val shortSide = minOf(width, height)
                currentWidth = if (portraitFlag) shortSide else longSide
                currentHeight = if (portraitFlag) longSide else shortSide
            }
            if (fps != null && fps > 0) {
                currentFps = fps
            }
            if (bitrate != null && bitrate > 0) {
                currentVideoBitrate = bitrate
            }

            detachSharedPreviewIfAttached(camera)
            if (camera.isRecording) {
                try {
                    camera.stopRecord()
                } catch (_: Exception) {}
            }
            if (camera.isOnPreview) {
                try {
                    camera.stopPreview()
                } catch (_: Exception) {}
            }
            try {
                camera.resetVideoEncoder()
            } catch (_: Exception) {}

            camera.forceCodecType(CodecUtil.CodecType.HARDWARE, CodecUtil.CodecType.HARDWARE)
            camera.setVideoCodec(VideoCodec.H264)
            camera.setAudioCodec(AudioCodec.AAC)
            (camera.glInterface as? GlStreamInterface)?.setAspectRatioMode(AspectRatioMode.Adjust)

            val isPortraitMode = currentHeight > currentWidth
            val rotation = resolveDeviceRotation(currentWidth, currentHeight, isPortraitMode)
            val baseWidth = maxOf(currentWidth, currentHeight)
            val baseHeight = minOf(currentWidth, currentHeight)

            val videoPrepared = prepareVideoEncoderWithZeroLatency(camera, baseWidth, baseHeight, rotation)
            if (!videoPrepared) {
                throw IllegalStateException("SprzÄ™towy enkoder MediaCodec H.264 odrzuciĹ‚ konfiguracjÄ™ ${currentWidth}x${currentHeight}@${currentFps}fps")
            }

            prepareAudioWithFallback(camera)
            applyAudioMuteState(camera)

            camera.forceFpsLimit(false)
            val facing = camera.cameraFacing
            if (!camera.isOnPreview) {
                try {
                    camera.startPreview(facing, baseWidth, baseHeight, currentFps, rotation)
                } catch (e: Exception) {
                    Log.w(TAG, "startPreview warning: ${e.message}")
                }
            }
            enforceFixedAeFpsRange(currentFps)
        }

        camera.startRecord(filePath, object : RecordController.Listener {
            override fun onStatusChange(status: RecordController.Status) {
                Log.d(TAG, "RecordController status: $status")
                when (status) {
                    RecordController.Status.STARTED -> {
                        isRecordingActive = true
                        currentRecordPath = filePath
                        onStatusEvent?.invoke(
                            "RECORDING_STARTED",
                            mapOf("path" to filePath)
                        )
                    }
                    RecordController.Status.STOPPED -> {
                        isRecordingActive = false
                        val path = currentRecordPath ?: filePath
                        currentRecordPath = null
                        onStatusEvent?.invoke(
                            "RECORDING_STOPPED",
                            mapOf("path" to path)
                        )
                    }
                    RecordController.Status.RECORDING -> {
                        isRecordingActive = true
                    }
                    RecordController.Status.PAUSED, RecordController.Status.RESUMED -> {}
                }
            }
        })

        isRecordingActive = true
        currentRecordPath = filePath

        if (!isAlreadyStreaming) {
            attachSharedPreviewIfPossible(camera)
            if (burnScoreboardOnRecord) {
                attachAndRefreshScoreboardFilter(camera)
            } else {
                try {
                    camera.glInterface.clearFilters()
                } catch (_: Exception) {}
                scoreboardFilter = null
            }
        }
        if (kotlin.math.abs(currentZoomLevel - 1.0f) > 0.01f) {
            applyZoom(camera, currentZoomLevel)
        }

        Log.i(TAG, "RootEncoder hardware recording started: $filePath")
        onStatusEvent?.invoke(
            "RECORDING_STARTED",
            mapOf("path" to filePath)
        )
    }

    fun stopRecord(
        onSuccess: (String?) -> Unit = {},
        onError: (String) -> Unit = {}
    ) {
        scope.launch {
            try {
                val path = currentRecordPath
                synchronized(this@RootEncoderLiveStreamService) {
                    val camera = rtmpCamera2
                    if (camera?.isRecording == true) {
                        camera.stopRecord()
                    }
                    isRecordingActive = false
                    currentRecordPath = null

                    if (camera?.isStreaming != true && !isStreamingActive) {
                        try {
                            camera?.glInterface?.clearFilters()
                        } catch (_: Exception) {}
                        scoreboardFilter = null
                        detachSharedPreviewIfAttached(camera)
                        if (camera?.isOnPreview == true) {
                            try {
                                camera.stopPreview()
                            } catch (_: Exception) {}
                        }
                    }
                }
                onStatusEvent?.invoke(
                    "RECORDING_STOPPED",
                    mapOf("path" to (path ?: ""))
                )
                onSuccess(path)
            } catch (e: Exception) {
                Log.e(TAG, "stopRecord failed: ${e.message}", e)
                val msg = e.message ?: "BĹ‚Ä…d zatrzymania nagrywania"
                onError(msg)
            }
        }
    }

    fun switchCamera() {
        scope.launch {
            try {
                rtmpCamera2?.switchCamera()
            } catch (e: Exception) {
                Log.w(TAG, "switchCamera error: ${e.message}")
            }
        }
    }

    fun switchCameraById(cameraId: String) {
        scope.launch {
            try {
                val camera = rtmpCamera2 ?: return@launch
                if (camera.currentCameraId != cameraId) {
                    camera.switchCamera(cameraId)
                }
            } catch (e: Exception) {
                Log.w(TAG, "switchCameraById($cameraId) error: ${e.message}")
            }
        }
    }

    private fun applyZoom(camera: RtmpCamera2, level: Float) {
        try {
            val range = camera.zoomRange
            val minZoom = range?.lower ?: 0.5f
            val maxZoom = range?.upper ?: 8.0f
            camera.setZoom(level.coerceIn(minZoom, maxZoom))
        } catch (e: Exception) {
            Log.w(TAG, "setZoom error: ${e.message}")
        }
    }

    fun getZoomRange(): Pair<Float, Float>? {
        return try {
            val range = rtmpCamera2?.zoomRange ?: return null
            range.lower to range.upper
        } catch (e: Exception) {
            Log.w(TAG, "getZoomRange error: ${e.message}")
            null
        }
    }

    fun setZoom(level: Float) {
        currentZoomLevel = level
        scope.launch {
            val camera = rtmpCamera2 ?: return@launch
            applyZoom(camera, level)
        }
    }

    fun setTorch(enabled: Boolean) {
        scope.launch {
            try {
                val camera = rtmpCamera2 ?: return@launch
                if (enabled) {
                    camera.enableLantern()
                } else {
                    camera.disableLantern()
                }
            } catch (e: Exception) {
                Log.w(TAG, "setTorch error: ${e.message}")
            }
        }
    }

    fun setVideoStabilization(enabled: Boolean) {
        isStabilizationEnabled = enabled
        scope.launch {
            withActiveCamera2Request { builder, _, _, _, chars ->
                applyCamera2SettingsToBuilder(builder, chars)
            }
        }
    }

    fun setExposureCompensation(steps: Int) {
        exposureCompensationSteps = steps
        scope.launch {
            withActiveCamera2Request { builder, _, _, _, chars ->
                applyCamera2SettingsToBuilder(builder, chars)
            }
        }
    }

    fun setExposureLock(locked: Boolean) {
        isExposureLocked = locked
        scope.launch {
            withActiveCamera2Request { builder, _, _, _, chars ->
                applyCamera2SettingsToBuilder(builder, chars)
            }
        }
    }

    fun setFocusLock(locked: Boolean) {
        isFocusLocked = locked
        scope.launch {
            withActiveCamera2Request { builder, _, _, _, chars ->
                applyCamera2SettingsToBuilder(builder, chars)
            }
        }
    }

    fun applyNativeCameraSettings(
        stabilizationEnabled: Boolean? = null,
        exposureSteps: Int? = null,
        exposureLocked: Boolean? = null,
        focusLocked: Boolean? = null,
        zoom: Float? = null
    ) {
        stabilizationEnabled?.let { isStabilizationEnabled = it }
        exposureSteps?.let { exposureCompensationSteps = it }
        exposureLocked?.let { isExposureLocked = it }
        focusLocked?.let { isFocusLocked = it }
        zoom?.let { currentZoomLevel = it }
        scope.launch {
            val camera = rtmpCamera2
            if (camera != null && zoom != null) {
                applyZoom(camera, zoom)
            }
            withActiveCamera2Request { builder, _, _, _, chars ->
                applyCamera2SettingsToBuilder(builder, chars)
            }
        }
    }

    fun capturePreviewJpeg(
        quality: Int = 55,
        maxWidth: Int = 854,
        onResult: (ByteArray?) -> Unit
    ) {
        val camera = rtmpCamera2
        if (camera == null || (!isStreamingActive && !isRecordingActive && !camera.isOnPreview)) {
            onResult(null)
            return
        }
        val completed = AtomicBoolean(false)
        val timeoutJob = scope.launch {
            delay(550)
            if (completed.compareAndSet(false, true)) {
                onResult(null)
            }
        }
        try {
            camera.glInterface.takePhoto { bitmap ->
                if (bitmap == null) {
                    timeoutJob.cancel()
                    if (completed.compareAndSet(false, true)) {
                        onResult(null)
                    }
                    return@takePhoto
                }
                scope.launch(Dispatchers.Default) {
                    try {
                        val scaled = if (bitmap.width > maxWidth && maxWidth > 0) {
                            val ratio = maxWidth.toFloat() / bitmap.width.toFloat()
                            val targetH = (bitmap.height * ratio).toInt().coerceAtLeast(1)
                            android.graphics.Bitmap.createScaledBitmap(bitmap, maxWidth, targetH, true)
                        } else {
                            bitmap
                        }
                        val out = java.io.ByteArrayOutputStream()
                        scaled.compress(
                            android.graphics.Bitmap.CompressFormat.JPEG,
                            quality.coerceIn(20, 95),
                            out
                        )
                        if (scaled !== bitmap) {
                            scaled.recycle()
                        }
                        bitmap.recycle()
                        timeoutJob.cancel()
                        if (completed.compareAndSet(false, true)) {
                            onResult(out.toByteArray())
                        }
                    } catch (e: Exception) {
                        Log.w(TAG, "capturePreviewJpeg compress error: ${e.message}")
                        timeoutJob.cancel()
                        if (completed.compareAndSet(false, true)) {
                            onResult(null)
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "capturePreviewJpeg error: ${e.message}")
            timeoutJob.cancel()
            if (completed.compareAndSet(false, true)) {
                onResult(null)
            }
        }
    }

    private fun startKeyframeTimer() {
        keyframeJob?.cancel()
        keyframeJob = scope.launch {
            while (!isUserStopped && !hasTerminalError) {
                delay(2000L)
                if (isUserStopped || hasTerminalError) break
                val camera = rtmpCamera2 ?: break
                if (camera.isStreaming) {
                    try {
                        camera.requestKeyFrame()
                    } catch (e: Exception) {
                        Log.w(TAG, "requestKeyFrame warning: ${e.message}")
                    }
                }
            }
        }
    }

    private fun stopKeyframeTimer() {
        keyframeJob?.cancel()
        keyframeJob = null
    }

    suspend fun stopStream() = withContext(Dispatchers.IO) {
        isUserStopped = true
        isStreamingActive = false
        isReconnectingNative = false
        hasTerminalError = false
        reconnectStartedAtMs = 0L
        unregisterNetworkCallback()
        stopKeyframeTimer()
        reconnectJob?.cancel()
        reconnectJob = null
        bitrateAdapter?.reset()

        synchronized(this@RootEncoderLiveStreamService) {
            val isStillRecording = rtmpCamera2?.isRecording == true || isRecordingActive
            if (!isStillRecording) {
                try {
                    rtmpCamera2?.glInterface?.clearFilters()
                } catch (_: Exception) {}
                scoreboardFilter = null
                detachSharedPreviewIfAttached(rtmpCamera2)
            }
            try {
                if (rtmpCamera2?.isStreaming == true) {
                    rtmpCamera2?.stopStream()
                }
                if (!isStillRecording && rtmpCamera2?.isOnPreview == true) {
                    rtmpCamera2?.stopPreview()
                }
            } catch (e: Exception) {
                Log.w(TAG, "stopStream warning: ${e.message}")
            }
        }
        if (!isRecordingActive && rtmpCamera2?.isRecording != true) {
            delay(200)
        }
        onStatusEvent?.invoke("DISCONNECTED", mapOf("details" to "Transmisja zakoĹ„czona"))
    }

    fun release() {
        unregisterNetworkCallback()
        stopKeyframeTimer()
        try {
            orientationListener?.disable()
            orientationListener = null
        } catch (_: Exception) {}
        synchronized(this) {
            if (isRecordingActive || rtmpCamera2?.isRecording == true) {
                try {
                    rtmpCamera2?.stopRecord()
                } catch (_: Exception) {}
                isRecordingActive = false
                currentRecordPath = null
            }
        }
        scope.launch {
            try {
                stopStream()
            } catch (_: Exception) {}
        }
        synchronized(this) {
            sharedPreviewSurface?.release()
            sharedPreviewSurface = null
            sharedPreviewSurfaceTexture = null
        }
    }

    private fun buildEndpointUrl(rtmpUrl: String, streamKey: String): String {
        val cleanUrl = rtmpUrl.trim().trimEnd('/')
        if (cleanUrl.isEmpty()) return ""
        val cleanKey = streamKey.trim().trimStart('/')
        return if (cleanKey.isEmpty() || cleanUrl.endsWith("/$cleanKey")) {
            cleanUrl
        } else {
            "$cleanUrl/$cleanKey"
        }
    }

    /**
     * Resolves RTMP/RTMPS endpoints to a reachable IPv4 address so Android routers with
     * broken or local-only IPv6 advertisements do not fail Ktor SocketChannel with ENETUNREACH.
     */
    private fun resolveReachableEndpointUrl(endpoint: String): String {
        val uri = try {
            URI(endpoint.trim())
        } catch (e: Exception) {
            Log.w(TAG, "URI parse skipped for endpoint: ${e.message}")
            return endpoint
        }
        val scheme = uri.scheme?.lowercase() ?: return endpoint
        if (scheme != "rtmp" && scheme != "rtmps") return endpoint
        val host = uri.host?.takeIf { it.isNotBlank() } ?: return endpoint
        val port = if (uri.port > 0) uri.port else if (scheme == "rtmps") 443 else 1935
        val path = uri.rawPath ?: ""
        val query = uri.rawQuery?.let { "?$it" } ?: ""
        val suffix = "$path$query"

        val ipv4LiteralRegex = Regex("""^\d{1,3}(\.\d{1,3}){3}$""")
        if (ipv4LiteralRegex.matches(host) || host.equals("localhost", ignoreCase = true)) {
            return endpoint
        }

        val candidates = resolveHostCandidates(host)
        val ipv4Candidates = candidates.filterIsInstance<Inet4Address>()

        if (scheme == "rtmp") {
            val reachableIpv4 = findFirstReachableIp(ipv4Candidates, port)
                ?: ipv4Candidates.firstOrNull()?.hostAddress
            if (!reachableIpv4.isNullOrBlank()) {
                val resolved = "rtmp://$reachableIpv4:$port$suffix"
                Log.i(TAG, "Resolved RTMP endpoint $host:$port -> $reachableIpv4:$port")
                return resolved
            }
            return endpoint
        }

        // For rtmps:// check if Ktor's default InetAddress.getByName(host) route is reachable on port 443.
        val defaultReachable = try {
            val defaultAddr = InetAddress.getByName(host)
            isTcpReachable(defaultAddr, port)
        } catch (_: Exception) {
            false
        }
        if (defaultReachable) {
            return endpoint
        }

        val rtmpFallbackHost = when {
            host.equals("a.rtmps.youtube.com", ignoreCase = true) -> "a.rtmp.youtube.com"
            host.equals("b.rtmps.youtube.com", ignoreCase = true) -> "b.rtmp.youtube.com"
            else -> host
        }
        val rtmpIpv4Candidates = resolveHostCandidates(rtmpFallbackHost).filterIsInstance<Inet4Address>()
        val reachableRtmpIp = findFirstReachableIp(rtmpIpv4Candidates, 1935)
            ?: rtmpIpv4Candidates.firstOrNull()?.hostAddress
        if (!reachableRtmpIp.isNullOrBlank()) {
            val fallbackUrl = "rtmp://$reachableRtmpIp:1935$suffix"
            Log.w(TAG, "RTMPS $host:$port unreachable (IPv6/network); switching to IPv4 RTMP $reachableRtmpIp:1935")
            return fallbackUrl
        }
        return endpoint
    }

    private fun resolveHostCandidates(host: String): List<InetAddress> {
        val result = LinkedHashSet<InetAddress>()
        try {
            result.addAll(InetAddress.getAllByName(host))
        } catch (e: Exception) {
            Log.w(TAG, "InetAddress.getAllByName($host) warning: ${e.message}")
        }
        try {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm != null) {
                @Suppress("DEPRECATION")
                for (network in cm.allNetworks) {
                    val caps = cm.getNetworkCapabilities(network) ?: continue
                    if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue
                    try {
                        result.addAll(network.getAllByName(host))
                    } catch (_: Exception) {}
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "ConnectivityManager DNS lookup warning: ${e.message}")
        }
        // Always prioritize IPv4 addresses ahead of IPv6 addresses
        return result.sortedBy { if (it is Inet4Address) 0 else 1 }
    }

    private fun findFirstReachableIp(addresses: List<InetAddress>, port: Int): String? {
        for (addr in addresses) {
            if (isTcpReachable(addr, port)) {
                return addr.hostAddress
            }
        }
        return null
    }

    private fun isTcpReachable(address: InetAddress, port: Int, timeoutMs: Int = 1500): Boolean {
        return try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(address, port), timeoutMs)
                true
            }
        } catch (e: Exception) {
            Log.w(TAG, "TCP probe failed for ${address.hostAddress}:$port -> ${e.message}")
            false
        }
    }

    // =========================================================================
    // ConnectChecker (RootEncoder callbacks)
    // =========================================================================
    override fun onConnectionStarted(url: String) {
        Log.i(TAG, "RTMP connection started: $url")
        onStatusEvent?.invoke(
            "CONNECTING",
            mapOf("details" to "ĹÄ…czenie z serwerem RTMP...")
        )
    }

    override fun onConnectionSuccess() {
        Log.i(TAG, "RTMP connection SUCCESS")
        retryCount = 0
        reconnectStartedAtMs = 0L
        isReconnectingNative = false
        hasTerminalError = false
        isStreamingActive = true
        bitrateAdapter?.setMaxBitrate(currentVideoBitrate)
        bitrateAdapter?.reset()
        try {
            rtmpCamera2?.setVideoBitrateOnFly(currentVideoBitrate)
        } catch (_: Exception) {}
        startKeyframeTimer()
        onStatusEvent?.invoke(
            "CONNECTED",
            mapOf(
                "details" to "Połączono z serwerem nadawczym (MediaCodec + OpenGL)",
                "bitrate" to currentVideoBitrate,
                "fps" to currentFps,
                "width" to currentWidth,
                "height" to currentHeight,
                "isPortrait" to (currentHeight > currentWidth)
            )
        )
    }

    override fun onConnectionFailed(reason: String) {
        Log.e(TAG, "RTMP connection failed: $reason")
        isStreamingActive = false
        stopKeyframeTimer()
        if (isReconfiguring) {
            Log.i(TAG, "onConnectionFailed suppressed during reconfigureStream: $reason")
            return
        }
        scheduleReconnect(reason)
    }

    private fun scheduleReconnect(reason: String, immediateDelayMs: Long? = null) {
        val endpoint = lastEndpointUrl
        val nowMs = System.currentTimeMillis()
        if (reconnectStartedAtMs == 0L) {
            reconnectStartedAtMs = nowMs
        }
        val elapsedMs = nowMs - reconnectStartedAtMs
        val canRetry = !isUserStopped &&
            !hasTerminalError &&
            retryCount < maxRetries &&
            elapsedMs < maxReconnectDurationMs &&
            !endpoint.isNullOrEmpty()

        if (canRetry && endpoint != null) {
            isReconnectingNative = true
            if (immediateDelayMs == null) {
                retryCount++
            }
            val delayMs = immediateDelayMs ?: when (retryCount) {
                1 -> 2_000L
                2 -> 4_000L
                3 -> 8_000L
                4 -> 15_000L
                else -> 20_000L
            }
            onStatusEvent?.invoke(
                "RECONNECTING",
                mapOf(
                    "attempt" to retryCount,
                    "maxAttempts" to maxRetries,
                    "delayMs" to delayMs,
                    "details" to "Błąd połączenia ($reason). Ponawianie $retryCount/$maxRetries..."
                )
            )
            reconnectJob?.cancel()
            reconnectJob = scope.launch {
                delay(delayMs)
                if (!isUserStopped && !hasTerminalError && !isReconfiguring) {
                    try {
                        val isNetworkError = reason.contains("unreachable", ignoreCase = true) ||
                            reason.contains("network", ignoreCase = true) ||
                            reason.contains("route", ignoreCase = true) ||
                            reason.contains("timeout", ignoreCase = true)
                        val candidateBase = if (isNetworkError && endpoint.startsWith("rtmps://", ignoreCase = true)) {
                            endpoint
                                .replaceFirst("rtmps://", "rtmp://", ignoreCase = true)
                                .replace("a.rtmps.youtube.com", "a.rtmp.youtube.com", ignoreCase = true)
                                .replace("b.rtmps.youtube.com", "b.rtmp.youtube.com", ignoreCase = true)
                        } else {
                            endpoint
                        }
                        val resolvedEndpoint = resolveReachableEndpointUrl(candidateBase)
                        lastEndpointUrl = resolvedEndpoint
                        executeStartStreamInternal(resolvedEndpoint)
                    } catch (e: Exception) {
                        Log.e(TAG, "Reconnect attempt $retryCount failed: ${e.message}")
                        scheduleReconnect(e.message ?: "Błąd wznowienia połączenia RTMP")
                    }
                }
            }
        } else {
            isReconnectingNative = false
            reconnectStartedAtMs = 0L
            hasTerminalError = !isUserStopped
            unregisterNetworkCallback()
            stopKeyframeTimer()
            try {
                if (rtmpCamera2?.isStreaming == true) {
                    rtmpCamera2?.stopStream()
                }
                if (!isRecordingActive && rtmpCamera2?.isRecording != true && rtmpCamera2?.isOnPreview == true) {
                    rtmpCamera2?.stopPreview()
                }
            } catch (_: Exception) {}
            if (!isUserStopped) {
                onStatusEvent?.invoke(
                    "ERROR",
                    mapOf("error" to "Błąd połączenia RTMP: $reason")
                )
            }
        }
    }

    @Synchronized
    private fun registerNetworkCallback() {
        if (networkCallback != null) return
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                triggerImmediateReconnectOnNetworkRestored()
            }

            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                val hasInternet = networkCapabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                val isValidated = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    networkCapabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                } else {
                    true
                }
                if (hasInternet && isValidated) {
                    triggerImmediateReconnectOnNetworkRestored()
                }
            }
        }
        try {
            val request = NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            cm.registerNetworkCallback(request, callback)
            networkCallback = callback
        } catch (e: Exception) {
            Log.w(TAG, "registerNetworkCallback warning: ${e.message}")
        }
    }

    @Synchronized
    private fun unregisterNetworkCallback() {
        val callback = networkCallback ?: return
        networkCallback = null
        try {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            cm?.unregisterNetworkCallback(callback)
        } catch (e: Exception) {
            Log.w(TAG, "unregisterNetworkCallback warning: ${e.message}")
        }
    }

    private fun triggerImmediateReconnectOnNetworkRestored() {
        if (isReconnectingNative && !isUserStopped && !hasTerminalError && !isReconfiguring && !isStartingStream) {
            Log.i(TAG, "Network restored while reconnecting RTMP -> triggering immediate reconnect")
            scheduleReconnect("Sieć przywrócona", immediateDelayMs = 500L)
        }
    }

    override fun onNewBitrate(bitrate: Long) {
        onBitrateRtmp(bitrate)
        if (!isStreamingActive) return
        onStatusEvent?.invoke(
            "BITRATE_UPDATE",
            mapOf(
                "bitrate" to bitrate.toInt(),
                "fps" to currentFps,
                "droppedFrames" to (rtmpCamera2?.streamClient?.getDroppedVideoFrames() ?: 0L),
                "jitterMs" to 0.5
            )
        )
    }

    fun onBitrateRtmp(@Suppress("UNUSED_PARAMETER") bitrate: Long) {
        // Wyłączono dynamiczne obniżanie bitrate'u (YouTube Live CBR wymaga stałego bitrate np. 6800 kbps).
    }

    override fun onDisconnect() {
        Log.i(TAG, "RTMP disconnected")
        isStreamingActive = false
        stopKeyframeTimer()
        bitrateAdapter?.reset()
        if (isReconfiguring || isStartingStream || isReconnectingNative || isUserStopped || hasTerminalError) {
            Log.i(
                TAG,
                "onDisconnect suppressed (reconfiguring=$isReconfiguring, starting=$isStartingStream, " +
                    "reconnecting=$isReconnectingNative, userStopped=$isUserStopped, terminalError=$hasTerminalError)"
            )
            return
        }
        if (!lastEndpointUrl.isNullOrEmpty()) {
            Log.w(TAG, "Unexpected RTMP disconnect -> scheduling automatic reconnect")
            scheduleReconnect("Rozłączono z serwerem RTMP")
            return
        }
        onStatusEvent?.invoke(
            "DISCONNECTED",
            mapOf("details" to "Rozłączono z serwerem RTMP")
        )
    }

    override fun onAuthError() {
        Log.e(TAG, "RTMP authentication error")
        isStreamingActive = false
        isReconnectingNative = false
        reconnectStartedAtMs = 0L
        hasTerminalError = true
        unregisterNetworkCallback()
        stopKeyframeTimer()
        try {
            if (rtmpCamera2?.isStreaming == true) {
                rtmpCamera2?.stopStream()
            }
            if (!isRecordingActive && rtmpCamera2?.isRecording != true && rtmpCamera2?.isOnPreview == true) {
                rtmpCamera2?.stopPreview()
            }
        } catch (_: Exception) {}
        onStatusEvent?.invoke(
            "ERROR",
            mapOf("error" to "Błąd autoryzacji klucza strumienia RTMP")
        )
    }

    override fun onAuthSuccess() {
        Log.i(TAG, "RTMP authentication success")
    }

    /**
     * Inspects local hardware MediaCodec capabilities for H.264 / AVC.
     */
    fun validateEncoderCapabilities(): Map<String, Any> {
        cachedCapabilities?.let { return it }
        var isH264Supported = false
        var isHighProfileSupported = false
        var isCbrSupported = false
        var maxWidth = 0
        var maxHeight = 0
        var maxFps = 0

        try {
            val codecList = MediaCodecList(MediaCodecList.REGULAR_CODECS)
            for (info in codecList.codecInfos) {
                if (!info.isEncoder) continue
                for (type in info.supportedTypes) {
                    if (type.equals(MediaFormat.MIMETYPE_VIDEO_AVC, ignoreCase = true)) {
                        isH264Supported = true
                        val caps = info.getCapabilitiesForType(type)

                        val encCaps = caps.encoderCapabilities
                        if (encCaps != null && encCaps.isBitrateModeSupported(MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)) {
                            isCbrSupported = true
                        }

                        for (pl in caps.profileLevels) {
                            if (pl.profile == MediaCodecInfo.CodecProfileLevel.AVCProfileHigh) {
                                isHighProfileSupported = true
                            }
                        }

                        val vidCaps = caps.videoCapabilities
                        if (vidCaps != null) {
                            maxWidth = maxOf(maxWidth, vidCaps.supportedWidths.upper)
                            maxHeight = maxOf(maxHeight, vidCaps.supportedHeights.upper)
                            maxFps = maxOf(maxFps, vidCaps.supportedFrameRates.upper.toInt())
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "validateEncoderCapabilities exception: ${e.message}")
        }

        return mapOf(
            "isH264Supported" to isH264Supported,
            "isHighProfileSupported" to isHighProfileSupported,
            "isCbrSupported" to isCbrSupported,
            "maxSupportedWidth" to maxWidth,
            "maxSupportedHeight" to maxHeight,
            "maxSupportedFps" to maxFps,
            "compliantWithYouTube" to (isH264Supported && isHighProfileSupported && isCbrSupported)
        ).also { cachedCapabilities = it }
    }
}
