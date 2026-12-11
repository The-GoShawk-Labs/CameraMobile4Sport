import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:volleylive/core/security/log_sanitizer.dart';
import 'package:volleylive/domain/models/scoreboard_burn_in_state.dart';
import 'package:volleylive/domain/models/streaming_config.dart';

enum NativeStreamStatus {
  idle,
  connecting,
  streaming,
  connected,
  disconnected,
  reconnecting,
  stopped,
  error,
}

enum StreamEventType {
  connecting,
  connected,
  disconnected,
  reconnecting,
  error,
  bitrateUpdate,
}

class StreamTelemetry {
  final int bitrateBps;
  final int fps;
  final int droppedFrames;
  final double jitterMs;
  final DateTime timestamp;

  const StreamTelemetry({
    this.bitrateBps = 0,
    this.fps = 0,
    this.droppedFrames = 0,
    this.jitterMs = 0.0,
    required this.timestamp,
  });

  int get bitrateKbps => bitrateBps ~/ 1000;
  double get bitrateMbps => bitrateBps / 1000000.0;

  factory StreamTelemetry.fromMap(Map<dynamic, dynamic> map) {
    return StreamTelemetry(
      bitrateBps:
          (map['bitrate'] as num?)?.toInt() ??
          ((map['bitrateKbps'] as num?)?.toInt() ?? 0) * 1000,
      fps: (map['fps'] as num?)?.toInt() ?? 0,
      droppedFrames: (map['droppedFrames'] as num?)?.toInt() ?? 0,
      jitterMs: (map['jitterMs'] as num?)?.toDouble() ?? 0.0,
      timestamp: DateTime.now(),
    );
  }
}

class StreamEvent {
  final StreamEventType type;
  final String? message;
  final StreamTelemetry? telemetry;
  final int? attempt;
  final int? maxAttempts;
  final DateTime timestamp;

  StreamEvent({
    required this.type,
    this.message,
    this.telemetry,
    this.attempt,
    this.maxAttempts,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();

  @override
  String toString() =>
      'StreamEvent(type: $type, message: $message, telemetry: $telemetry)';
}

/// Native bridge connecting Flutter match state with hardware video rendering engines:
/// - Android: pedroSG94/RootEncoder (RtmpCamera2 + MediaCodec H.264/AAC + OpenGL ImageObjectFilterRender)
/// - iOS: HaishinKit (HaishinKit.swift) with VideoToolbox H.264 High Profile
class NativeStreamBurnerBridge {
  static const MethodChannel _methodChannel = MethodChannel(
    'com.goshawk.volleylive/live_stream_bridge',
  );
  static const EventChannel _eventChannel = EventChannel(
    'com.goshawk.volleylive/stream_events',
  );

  static final NativeStreamBurnerBridge _instance =
      NativeStreamBurnerBridge._internal();
  factory NativeStreamBurnerBridge() => _instance;

  final _statusController = StreamController<NativeStreamStatus>.broadcast();
  Stream<NativeStreamStatus> get statusStream => _statusController.stream;
  NativeStreamStatus _currentStatus = NativeStreamStatus.idle;
  NativeStreamStatus get currentStatus => _currentStatus;

  final _eventController = StreamController<StreamEvent>.broadcast();
  Stream<StreamEvent> get eventStream => _eventController.stream;

  final _telemetryController = StreamController<StreamTelemetry>.broadcast();
  Stream<StreamTelemetry> get telemetryStream => _telemetryController.stream;

  StreamTelemetry _lastTelemetry = StreamTelemetry(timestamp: DateTime.now());
  StreamTelemetry get lastTelemetry => _lastTelemetry;

  VolleyballScoreboardState? _lastState;
  Map<String, dynamic>? _lastDataMap;
  String _lastAnchorPosition = ScoreboardAnchorPosition.topLeft.name;
  String get lastAnchorPosition => _lastAnchorPosition;
  String _lastStyle = ScoreboardThemeStyle.tvProBroadcast.name;
  String get lastStyle => _lastStyle;
  bool _isOverlayVisible = true;
  bool get isOverlayVisible => _isOverlayVisible;
  double _overlayScale = 1.0;
  double get overlayScale => _overlayScale;
  bool _isAudioMuted = false;
  bool get isAudioMuted => _isAudioMuted;
  String _lastMatchClock = '';
  String get lastMatchClock => _lastMatchClock;
  bool _lastShowMatchClock = false;
  bool get lastShowMatchClock => _lastShowMatchClock;

  /// Explicitly resets cached match clock to 00:00 (used by MatchProvider.resetMatchTimer).
  void resetMatchClock() {
    _lastMatchClock = '00:00';
    _lastShowMatchClock = false;
  }
  int? _previewTextureId;
  int? get previewTextureId => _previewTextureId;
  bool? _lastIsPortrait;
  bool get isPortraitStream => _lastIsPortrait ?? false;
  StreamSubscription? _eventSubscription;

  bool _isRecording = false;
  bool get isRecording => _isRecording;
  String? _lastRecordPath;
  String? get lastRecordPath => _lastRecordPath;

  bool get isStreaming =>
      _currentStatus == NativeStreamStatus.streaming ||
      _currentStatus == NativeStreamStatus.connected ||
      _currentStatus == NativeStreamStatus.connecting ||
      _currentStatus == NativeStreamStatus.reconnecting;

  // Auto-reconnect retry configuration
  int _retryAttempt = 0;
  final int _maxRetryAttempts = 60;
  Timer? _reconnectTimer;
  StreamConfig? _lastConfig;
  String? _lastRtmpUrl;
  String? _lastStreamKey;
  bool _intentionalStop = false;
  bool _isReconfiguring = false;

  NativeStreamBurnerBridge._internal() {
    _initEventListener();
  }

  /// Queries the shared Flutter TextureRegistry ID attached to RootEncoder's GlStreamInterface.
  Future<int?> ensurePreviewTextureId() async {
    if (_previewTextureId != null) return _previewTextureId;
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    try {
      final dynamic id = await _methodChannel.invokeMethod('getPreviewTextureId');
      if (id is num) {
        _previewTextureId = id.toInt();
      }
    } catch (_) {}
    return _previewTextureId;
  }

  void _initEventListener() {
    _eventSubscription?.cancel();
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      _eventSubscription = _eventChannel.receiveBroadcastStream().listen(
        (dynamic event) {
          if (event is Map) {
            _handlePlatformEvent(event);
          }
        },
        onError: (err) {
          debugPrint('[NativeStreamBurnerBridge] Event channel error: $err');
          _setStatus(NativeStreamStatus.error);
          _eventController.add(
            StreamEvent(type: StreamEventType.error, message: err.toString()),
          );
        },
      );
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] Event channel init ignored: $e');
    }
  }

  void _handlePlatformEvent(Map<dynamic, dynamic> map) {
    final statusStr = map['status'] as String?;
    final details = map['details'] as String? ?? map['message'] as String?;
    final error = map['error'] as String?;
    final texId = map['previewTextureId'];
    if (texId is num) {
      _previewTextureId = texId.toInt();
    }
    final isPortraitEvt = map['isPortrait'];
    if (isPortraitEvt is bool) {
      _lastIsPortrait = isPortraitEvt;
    }

    switch (statusStr) {
      case 'CONNECTING':
        _setStatus(NativeStreamStatus.connecting);
        _eventController.add(
          StreamEvent(
            type: StreamEventType.connecting,
            message: details ?? 'Nawiązywanie połączenia RTMP/RTMPS...',
          ),
        );
        break;

      case 'CONNECTED':
      case 'STREAMING':
        _retryAttempt = 0;
        _setStatus(NativeStreamStatus.streaming);
        _eventController.add(
          StreamEvent(
            type: StreamEventType.connected,
            message: details ?? 'Transmisja aktywna (połączono)',
          ),
        );
        break;

      case 'DISCONNECTED':
      case 'STOPPED':
        if (_intentionalStop || _isReconfiguring) {
          _reconnectTimer?.cancel();
          _setStatus(NativeStreamStatus.stopped);
          _eventController.add(
            StreamEvent(
              type: StreamEventType.disconnected,
              message: details ?? 'Transmisja zakończona.',
            ),
          );
        } else if (_currentStatus == NativeStreamStatus.error ||
            _currentStatus == NativeStreamStatus.reconnecting) {
          debugPrint(
            '[NativeStreamBurnerBridge] Ignoring duplicate DISCONNECTED while status=$_currentStatus',
          );
        } else {
          _handleConnectionDrop(details ?? 'Utracono połączenie z serwerem');
        }
        break;

      case 'RECONNECTING':
        _reconnectTimer?.cancel();
        _setStatus(NativeStreamStatus.reconnecting);
        _eventController.add(
          StreamEvent(
            type: StreamEventType.reconnecting,
            message: details ?? 'Próba ponownego połączenia...',
            attempt: (map['attempt'] as num?)?.toInt(),
            maxAttempts: (map['maxAttempts'] as num?)?.toInt(),
          ),
        );
        break;

      case 'BITRATE_UPDATE':
        final telemetry = StreamTelemetry.fromMap(map);
        _lastTelemetry = telemetry;
        _telemetryController.add(telemetry);
        _eventController.add(
          StreamEvent(
            type: StreamEventType.bitrateUpdate,
            telemetry: telemetry,
          ),
        );
        break;

      case 'RECORDING_STARTED':
        _isRecording = true;
        final startPath = map['path'] as String?;
        if (startPath != null && startPath.isNotEmpty) {
          _lastRecordPath = startPath;
        }
        break;

      case 'RECORDING_STOPPED':
      case 'RECORDING_SEGMENT_COMPLETED':
        _isRecording = false;
        final stopPath = map['path'] as String?;
        if (stopPath != null && stopPath.isNotEmpty) {
          _lastRecordPath = stopPath;
        }
        break;

      case 'ERROR':
        _reconnectTimer?.cancel();
        _retryAttempt = 0;
        _setStatus(NativeStreamStatus.error);
        _eventController.add(
          StreamEvent(
            type: StreamEventType.error,
            message: error ?? details ?? 'Wystąpił błąd streamingu',
          ),
        );
        break;
    }
  }

  void _handleConnectionDrop(String reason) {
    if (_intentionalStop || _isReconfiguring) {
      debugPrint(
        '[NativeStreamBurnerBridge] Connection drop ignored (intentionalStop: $_intentionalStop, isReconfiguring: $_isReconfiguring)',
      );
      return;
    }
    if (_retryAttempt < _maxRetryAttempts && _lastRtmpUrl != null) {
      _retryAttempt++;
      _setStatus(NativeStreamStatus.reconnecting);
      final delaySeconds = (_retryAttempt * 2).clamp(2, 20);

      debugPrint(
        '[NativeStreamBurnerBridge] Network drop detected ($reason). Retrying in $delaySeconds s (Attempt $_retryAttempt/$_maxRetryAttempts)...',
      );

      _eventController.add(
        StreamEvent(
          type: StreamEventType.reconnecting,
          message:
              'Utrata połączenia ($reason). Wznawianie za ${delaySeconds}s (próba $_retryAttempt/$_maxRetryAttempts)...',
          attempt: _retryAttempt,
          maxAttempts: _maxRetryAttempts,
        ),
      );

      _reconnectTimer?.cancel();
      _reconnectTimer = Timer(Duration(seconds: delaySeconds), () async {
        if (_currentStatus == NativeStreamStatus.reconnecting) {
          await _executeReconnection();
        }
      });
    } else {
      _setStatus(NativeStreamStatus.error);
      _eventController.add(
        StreamEvent(
          type: StreamEventType.error,
          message:
              'Transmisja przerwana po $_maxRetryAttempts nieudanych próbach reconnectu: $reason',
        ),
      );
    }
  }

  Future<void> _executeReconnection() async {
    final url = _lastRtmpUrl;
    final key = _lastStreamKey ?? '';
    final state = _lastState;
    if (url != null) {
      try {
        if (state != null) {
          await startLiveStream(
            rtmpUrl: url,
            streamKey: key,
            initialState: state,
            config: _lastConfig,
          );
        } else {
          final cfg = _lastConfig ?? const StreamConfig();
          await startStream(
            url,
            cfg.width,
            cfg.height,
            cfg.videoBitrate,
            cfg.fps,
            streamKey: key,
            scoreboardData: _lastDataMap,
          );
        }
      } catch (e) {
        debugPrint(
          '[NativeStreamBurnerBridge] Reconnection attempt failed: $e',
        );
      }
    }
  }

  void _setStatus(NativeStreamStatus status) {
    _currentStatus = status;
    _statusController.add(status);
  }

  // ===========================================================================
  // CORE ROOTENCODER METHOD CHANNEL API
  // ===========================================================================

  /// Starts hardware-encoded RTMP/RTMPS stream via RootEncoder (RtmpCamera2 + MediaCodec + OpenGL).
  Future<bool> startStream(
    String rtmpUrl,
    int width,
    int height,
    int bitrate,
    int fps, {
    String? streamKey,
    Map<String, dynamic>? scoreboardData,
    bool? isPortrait,
  }) async {
    _intentionalStop = false;
    _lastRtmpUrl = rtmpUrl;
    _lastStreamKey = streamKey ?? '';
    if (isPortrait != null) {
      _lastIsPortrait = isPortrait;
    } else if (width > 0 && height > 0 && width < height) {
      _lastIsPortrait = true;
    }
    _setStatus(NativeStreamStatus.connecting);
    unawaited(ensurePreviewTextureId());

    final bool? effectivePortrait = isPortrait ?? _lastIsPortrait ?? (width < height ? true : null);
    final bool portraitDim = effectivePortrait ?? false;
    final safeWidth = portraitDim
        ? ((width > 0 && height > 0 ? (width < height ? width : height) : 1080) & ~1)
        : ((width > 0 && height > 0 ? (width > height ? width : height) : 1920) & ~1);
    final safeHeight = portraitDim
        ? ((width > 0 && height > 0 ? (width > height ? width : height) : 1920) & ~1)
        : ((width > 0 && height > 0 ? (width < height ? width : height) : 1080) & ~1);
    final safeFps = (fps > 0 ? fps : 30).clamp(15, 60);
    final safeBitrate = bitrate > 0 ? bitrate : 4000000;

    try {
      final args = <String, dynamic>{
        'rtmpUrl': rtmpUrl,
        'streamKey': streamKey ?? '',
        'width': safeWidth,
        'height': safeHeight,
        'bitrate': safeBitrate,
        'videoBitrate': safeBitrate,
        'fps': safeFps,
        'audioBitrate': 128000,
        'gopSeconds': 2.0,
        'profile': 'high',
        'bitrateMode': 'CBR',
        'scoreboard': scoreboardData,
      };
      if (effectivePortrait != null) {
        args['isPortrait'] = effectivePortrait;
      }
      final bool? success = await _methodChannel.invokeMethod('startStream', args);
      if (success == true) {
        _setStatus(NativeStreamStatus.streaming);
        return true;
      } else {
        _setStatus(NativeStreamStatus.error);
        return false;
      }
    } on PlatformException catch (e) {
      debugPrint(
        '[NativeStreamBurnerBridge] startStream failed: ${LogSanitizer.sanitize(e.message ?? '')}',
      );
      _setStatus(NativeStreamStatus.error);
      return false;
    }
  }

  /// Informacja diagnostyczna (do testów bezpieczeństwa), czy w pamięci RAM zalegają
  /// dane punktu RTMP / klucza strumienia.
  bool get hasCachedCredentials =>
      (_lastRtmpUrl?.isNotEmpty ?? false) ||
      (_lastStreamKey?.isNotEmpty ?? false);

  /// Stops active RootEncoder RTMP/RTMPS broadcast, releases hardware MediaCodec & Camera2,
  /// and wipes cached RTMP credentials from RAM (SEC-2).
  Future<void> stopStream() async {
    _intentionalStop = true;
    _reconnectTimer?.cancel();
    _retryAttempt = 0;
    _lastRtmpUrl = null;
    _lastStreamKey = null;
    try {
      await _methodChannel.invokeMethod('stopStream');
      _setStatus(NativeStreamStatus.stopped);
      _eventController.add(
        StreamEvent(
          type: StreamEventType.disconnected,
          message: 'Transmisja zatrzymana przez użytkownika',
        ),
      );
    } on PlatformException catch (e) {
      debugPrint(
        '[NativeStreamBurnerBridge] stopStream error: ${LogSanitizer.sanitize(e.message ?? '')}',
      );
    }
  }

  /// Starts hardware MP4 recording using RootEncoder's RecordController.
  /// Shares single running MediaCodec instance with RTMP streaming (Zero-Overhead / Single-Encode, Dual-Mux).
  Future<bool> startRecord(
    String filePath, {
    int? width,
    int? height,
    int? fps,
    int? bitrate,
    bool? isPortrait,
    bool burnScoreboard = true,
  }) async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      _isRecording = true;
      _lastRecordPath = filePath;
      return true;
    }
    try {
      final args = <String, dynamic>{
        'filePath': filePath,
        'burnScoreboard': burnScoreboard,
      };
      if (width != null) args['width'] = width;
      if (height != null) args['height'] = height;
      if (fps != null) args['fps'] = fps;
      if (bitrate != null) args['bitrate'] = bitrate;
      if (isPortrait != null) args['isPortrait'] = isPortrait;

      final bool? success = await _methodChannel.invokeMethod('startRecord', args);
      if (success == true) {
        _isRecording = true;
        _lastRecordPath = filePath;
        return true;
      }
      return false;
    } on PlatformException catch (e) {
      debugPrint('[NativeStreamBurnerBridge] startRecord failed: ${e.message}');
      return false;
    }
  }

  /// Stops hardware MP4 recording and returns the final saved file path.
  Future<String?> stopRecord() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      _isRecording = false;
      return _lastRecordPath;
    }
    try {
      final dynamic result = await _methodChannel.invokeMethod('stopRecord');
      _isRecording = false;
      if (result is String && result.isNotEmpty) {
        _lastRecordPath = result;
        return result;
      }
      return _lastRecordPath;
    } on PlatformException catch (e) {
      debugPrint('[NativeStreamBurnerBridge] stopRecord failed: ${e.message}');
      _isRecording = false;
      return null;
    }
  }

  /// Queries native layer for active hardware MP4 recording state.
  Future<bool> checkIsRecording() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return _isRecording;
    }
    try {
      final bool? res = await _methodChannel.invokeMethod('isRecording');
      if (res != null) _isRecording = res;
      return _isRecording;
    } catch (_) {
      return _isRecording;
    }
  }

  /// Queries native layer for active RTMP stream state.
  Future<bool> checkIsStreaming() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return isStreaming;
    }
    try {
      final bool? res = await _methodChannel.invokeMethod('isStreaming');
      return res ?? isStreaming;
    } catch (_) {
      return isStreaming;
    }
  }

  /// Pushes updated scoreboard data to native VolleyballScoreboardBitmapRenderer + ImageObjectFilterRender.
  /// Deduplicates identical payloads so OpenGL texture upload occurs ONLY when score or 1s clock changes.
  Future<void> updateScoreboardData(
    Map<String, dynamic> data, {
    bool force = false,
  }) async {
    final merged = Map<String, dynamic>.from(data);
    merged['anchorPosition'] ??= _lastAnchorPosition;
    merged['style'] ??= _lastStyle;
    merged['scoreboardStyle'] ??= _lastStyle;
    if (merged['matchClock'] != null && (merged['matchClock'] as String).isNotEmpty) {
      _lastMatchClock = merged['matchClock'] as String;
    } else if (_lastMatchClock.isNotEmpty) {
      merged['matchClock'] = _lastMatchClock;
    }
    if (merged['showMatchClock'] is bool) {
      _lastShowMatchClock = merged['showMatchClock'] as bool;
    } else {
      merged['showMatchClock'] = _lastShowMatchClock;
    }

    if (!force && _lastDataMap != null && mapEquals(_lastDataMap, merged)) {
      return;
    }
    _lastDataMap = Map<String, dynamic>.from(merged);

    try {
      await _methodChannel.invokeMethod('updateScoreboardData', merged);
    } on PlatformException catch (e) {
      debugPrint(
        '[NativeStreamBurnerBridge] updateScoreboardData error: ${e.message}',
      );
    } on MissingPluginException {
      // Ignored in unit/widget test environments without native channel
    }
  }

  /// Sets one of the 6 scoreboard anchor positions in OpenGL space:
  /// topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight.
  Future<void> setScoreboardPosition(String position) async {
    final cleanPos = position.trim().isNotEmpty
        ? position.trim()
        : ScoreboardAnchorPosition.topLeft.name;
    _lastAnchorPosition = cleanPos;
    if (_lastState != null) {
      _lastState = _lastState!.copyWith(
        anchorPosition: ScoreboardAnchorPosition.fromName(cleanPos),
      );
    }
    try {
      await _methodChannel.invokeMethod('setScoreboardPosition', {
        'position': cleanPos,
      });
    } on PlatformException catch (e) {
      debugPrint(
        '[NativeStreamBurnerBridge] setScoreboardPosition error: ${e.message}',
      );
    }
  }

  /// Sets active scoreboard theme style in native OpenGL overlay without interrupting stream
  Future<void> setScoreboardStyle(String style) async {
    final cleanStyle = style.trim().isNotEmpty
        ? style.trim()
        : ScoreboardThemeStyle.tvProBroadcast.name;
    _lastStyle = cleanStyle;
    final resolvedEnum = ScoreboardThemeStyle.values.firstWhere(
      (e) => e.name == cleanStyle,
      orElse: () => ScoreboardThemeStyle.tvProBroadcast,
    );
    if (_lastState != null) {
      _lastState = _lastState!.copyWith(style: resolvedEnum);
      await updateScoreboard(_lastState!, force: true);
    } else if (_lastDataMap != null) {
      _lastDataMap!['style'] = cleanStyle;
      _lastDataMap!['scoreboardStyle'] = cleanStyle;
      await updateScoreboardData(_lastDataMap!, force: true);
    }
    try {
      await _methodChannel.invokeMethod('setScoreboardStyle', {
        'style': cleanStyle,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setScoreboardStyle error: $e');
    }
  }

  /// Sets scoreboard overlay visibility in native OpenGL layer
  Future<void> setOverlayVisibility(bool visible) async {
    _isOverlayVisible = visible;
    if (_lastState != null) {
      _lastState = _lastState!.copyWith(isOverlayVisible: visible);
    }
    if (_lastDataMap != null) {
      _lastDataMap!['isOverlayVisible'] = visible;
    }
    try {
      await _methodChannel.invokeMethod('setOverlayVisibility', {
        'visible': visible,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setOverlayVisibility error: $e');
    }
  }

  /// Sets scoreboard overlay scale factor (0.5 .. 1.8) in native OpenGL layer
  Future<void> setOverlayScale(double scale) async {
    final clamped = scale.clamp(0.5, 1.8);
    _overlayScale = clamped;
    if (_lastState != null) {
      _lastState = _lastState!.copyWith(scale: clamped);
    }
    if (_lastDataMap != null) {
      _lastDataMap!['scale'] = clamped;
    }
    try {
      await _methodChannel.invokeMethod('setOverlayScale', {
        'scale': clamped,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setOverlayScale error: $e');
    }
  }

  /// Mutes or unmutes hardware microphone audio on active RTMP stream
  Future<void> setAudioMuted(bool muted) async {
    _isAudioMuted = muted;
    if (_lastConfig != null) {
      _lastConfig = _lastConfig!.copyWith(isAudioMuted: muted);
    }
    try {
      await _methodChannel.invokeMethod('setAudioMuted', {
        'muted': muted,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setAudioMuted error: $e');
    }
  }

  /// Sets hardware camera zoom level (e.g. 0.5 .. 8.0) on active RootEncoder session
  Future<void> setZoom(double zoom) async {
    try {
      await _methodChannel.invokeMethod('setZoom', {
        'zoom': zoom.clamp(0.4, 10.0),
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setZoom error: $e');
    }
  }

  /// Queries hardware camera zoom range from active RootEncoder session
  Future<({double min, double max})?> getZoomRange() async {
    try {
      final result = await _methodChannel.invokeMapMethod<String, dynamic>(
        'getZoomRange',
      );
      if (result == null) return null;
      final min = (result['min'] as num?)?.toDouble();
      final max = (result['max'] as num?)?.toDouble();
      if (min == null || max == null || max < min) return null;
      return (min: min, max: max);
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] getZoomRange error: $e');
      return null;
    }
  }

  /// Queries Camera2 zoom range and physical ultra-wide lens capabilities.
  Future<({
    double minZoom,
    double maxZoom,
    bool hasUltraWide,
    String? ultraWideCameraId,
    String? standardCameraId,
  })?> getCameraZoomCapabilities() async {
    try {
      final result = await _methodChannel.invokeMapMethod<String, dynamic>(
        'getCameraZoomCapabilities',
      );
      if (result == null) return null;
      final minZoom = (result['minZoom'] as num?)?.toDouble() ?? 1.0;
      final maxZoom = (result['maxZoom'] as num?)?.toDouble() ?? 8.0;
      final hasUltraWide = result['hasUltraWide'] as bool? ?? (minZoom < 1.0);
      final ultraWideCameraId = result['ultraWideCameraId'] as String?;
      final standardCameraId = result['standardCameraId'] as String?;
      return (
        minZoom: minZoom,
        maxZoom: maxZoom,
        hasUltraWide: hasUltraWide,
        ultraWideCameraId: ultraWideCameraId,
        standardCameraId: standardCameraId,
      );
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] getCameraZoomCapabilities error: $e');
      return null;
    }
  }

  /// Switches active RootEncoder session to a specific Android Camera2 ID.
  Future<void> switchCameraById(String cameraId) async {
    try {
      await _methodChannel.invokeMethod('switchCameraById', {
        'cameraId': cameraId,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] switchCameraById error: $e');
    }
  }

  /// Toggles hardware camera torch/lantern on active RootEncoder session
  Future<void> setTorch(bool enabled) async {
    try {
      await _methodChannel.invokeMethod('setTorch', {
        'enabled': enabled,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setTorch error: $e');
    }
  }

  Future<void> setVideoStabilization(bool enabled) async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      await _methodChannel.invokeMethod('setVideoStabilization', {
        'enabled': enabled,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setVideoStabilization error: $e');
    }
  }

  Future<void> setExposureCompensation(int steps) async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      await _methodChannel.invokeMethod('setExposureCompensation', {
        'steps': steps,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setExposureCompensation error: $e');
    }
  }

  Future<void> setExposureLock(bool locked) async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      await _methodChannel.invokeMethod('setExposureLock', {
        'locked': locked,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setExposureLock error: $e');
    }
  }

  Future<void> setFocusLock(bool locked) async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      await _methodChannel.invokeMethod('setFocusLock', {
        'locked': locked,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] setFocusLock error: $e');
    }
  }

  Future<void> applyNativeCameraSettings({
    bool? stabilizationEnabled,
    int? exposureSteps,
    bool? exposureLocked,
    bool? focusLocked,
    double? zoom,
  }) async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      final args = <String, dynamic>{};
      if (stabilizationEnabled != null) {
        args['stabilizationEnabled'] = stabilizationEnabled;
      }
      if (exposureSteps != null) args['exposureSteps'] = exposureSteps;
      if (exposureLocked != null) args['exposureLocked'] = exposureLocked;
      if (focusLocked != null) args['focusLocked'] = focusLocked;
      if (zoom != null) args['zoom'] = zoom;
      await _methodChannel.invokeMethod('applyNativeCameraSettings', args);
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] applyNativeCameraSettings error: $e');
    }
  }

  Future<Map<String, dynamic>?> getNativeCameraCapabilities() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return null;
    try {
      final res = await _methodChannel.invokeMethod<Map<dynamic, dynamic>>(
        'getNativeCameraCapabilities',
      );
      if (res == null) return null;
      return Map<String, dynamic>.from(res);
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] getNativeCameraCapabilities error: $e');
      return null;
    }
  }

  /// Captures a scaled JPEG frame from the active RootEncoder OpenGL pipeline for P2P preview
  Future<Uint8List?> capturePreviewJpeg({int quality = 55, int maxWidth = 854}) async {
    if (!isStreaming && !_isRecording) return null;
    try {
      final bytes = await _methodChannel
          .invokeMethod<Uint8List>('capturePreviewJpeg', {
            'quality': quality,
            'maxWidth': maxWidth,
          })
          .timeout(const Duration(milliseconds: 650), onTimeout: () => null);
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// Dynamically updates stream orientation (portrait vs landscape) in native encoder & OpenGL filters.
  Future<void> updateOrientation({required bool isPortrait}) async {
    _lastIsPortrait = isPortrait;
    try {
      await _methodChannel.invokeMethod('updateOrientation', {
        'isPortrait': isPortrait,
      });
    } catch (e) {
      debugPrint('[NativeStreamBurnerBridge] updateOrientation error: $e');
    }
  }

  /// Safely reconfigures stream FPS on active stream and camera preview.
  Future<bool> reconfigureFps(int fps) async {
    _isReconfiguring = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final safeFps = fps.clamp(15, 60);
    if (_lastConfig != null) {
      _lastConfig = _lastConfig!.copyWith(fps: safeFps);
    }
    try {
      final bool? success = await _methodChannel.invokeMethod('reconfigureFps', {
        'fps': safeFps,
      });
      return success ?? false;
    } on PlatformException catch (e) {
      debugPrint('[NativeStreamBurnerBridge] reconfigureFps error: ${e.message}');
      return false;
    } finally {
      _isReconfiguring = false;
    }
  }

  /// Full dynamic reconfiguration of encoder, camera capture session, and preview surface.
  Future<bool> reconfigureStream({
    required int width,
    required int height,
    required int fps,
    required int bitrate,
    bool? isPortrait,
  }) async {
    _isReconfiguring = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final bool? effectivePortrait = isPortrait ?? _lastIsPortrait ?? (width < height ? true : null);
    final safeFps = fps.clamp(15, 60);
    final safeBitrate = bitrate > 0 ? bitrate : 4000000;
    try {
      final args = <String, dynamic>{
        'width': width,
        'height': height,
        'fps': safeFps,
        'bitrate': safeBitrate,
        'videoBitrate': safeBitrate,
      };
      if (effectivePortrait != null) {
        args['isPortrait'] = effectivePortrait;
      }
      final bool? success = await _methodChannel.invokeMethod('reconfigureStream', args);
      return success ?? false;
    } on PlatformException catch (e) {
      debugPrint('[NativeStreamBurnerBridge] reconfigureStream error: ${e.message}');
      return false;
    } finally {
      _isReconfiguring = false;
    }
  }

  // ===========================================================================
  // COMPATIBILITY WRAPPERS
  // ===========================================================================

  Future<bool> initializeStream(StreamConfig config, {bool? isPortrait}) async {
    _lastConfig = config;
    _lastAnchorPosition = config.anchorPosition.name;
    if (isPortrait != null) {
      _lastIsPortrait = isPortrait;
    }
    try {
      final map = config.toMap();
      final effectivePortrait = isPortrait ?? _lastIsPortrait;
      if (effectivePortrait != null) {
        map['isPortrait'] = effectivePortrait;
      }
      final bool? success = await _methodChannel.invokeMethod(
        'initializeStream',
        map,
      );
      return success ?? false;
    } on PlatformException catch (_) {
      return await initialize(
        width: config.width,
        height: config.height,
        fps: config.fps,
        videoBitrateBps: config.videoBitrate,
        audioBitrateBps: config.audioBitrate,
        isPortrait: isPortrait,
      );
    }
  }

  Future<bool> initialize({
    int width = 1920,
    int height = 1080,
    int fps = 30,
    int videoBitrateBps = 4500000,
    int audioBitrateBps = 128000,
    bool? isPortrait,
  }) async {
    if (isPortrait != null) {
      _lastIsPortrait = isPortrait;
    } else if (width > 0 && height > 0 && width < height) {
      _lastIsPortrait = true;
    }
    final bool? effectivePortrait = isPortrait ?? _lastIsPortrait ?? (width < height ? true : null);
    final bool portraitDim = effectivePortrait ?? false;
    final safeWidth = portraitDim
        ? ((width > 0 && height > 0 ? (width < height ? width : height) : 1080) & ~1)
        : ((width > 0 && height > 0 ? (width > height ? width : height) : 1920) & ~1);
    final safeHeight = portraitDim
        ? ((width > 0 && height > 0 ? (width > height ? width : height) : 1920) & ~1)
        : ((width > 0 && height > 0 ? (width < height ? width : height) : 1080) & ~1);

    try {
      final args = <String, dynamic>{
        'width': safeWidth,
        'height': safeHeight,
        'fps': fps,
        'videoBitrate': videoBitrateBps,
        'audioBitrate': audioBitrateBps,
        'gopSeconds': 2.0,
        'profile': 'high',
        'bitrateMode': 'CBR',
      };
      if (effectivePortrait != null) {
        args['isPortrait'] = effectivePortrait;
      }
      final bool? success = await _methodChannel.invokeMethod('initialize', args);
      return success ?? false;
    } on PlatformException catch (e) {
      debugPrint('[NativeStreamBurnerBridge] Init failed: ${e.message}');
      return false;
    }
  }

  Future<Map<String, dynamic>> validateEncoderCapabilities() async {
    try {
      final dynamic result = await _methodChannel.invokeMethod(
        'validateEncoderCapabilities',
      );
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
    } on PlatformException catch (e) {
      debugPrint(
        '[NativeStreamBurnerBridge] validateEncoderCapabilities failed: ${e.message}',
      );
    }
    return {
      'isH264Supported': true,
      'isHighProfileSupported': true,
      'isCbrSupported': true,
      'maxSupportedWidth': 1920,
      'maxSupportedHeight': 1080,
      'maxSupportedFps': 60,
      'compliantWithYouTube': true,
    };
  }

  Future<bool> startLiveStream({
    required String rtmpUrl,
    required String streamKey,
    required VolleyballScoreboardState initialState,
    StreamConfig? config,
    int width = 1920,
    int height = 1080,
    int fps = 30,
    int videoBitrateBps = 4500000,
    bool? isPortrait,
  }) async {
    _lastState = initialState;
    if (config != null) {
      _lastConfig = config;
      _lastAnchorPosition = config.anchorPosition.name;
    }

    final rawW = config?.width ?? width;
    final rawH = config?.height ?? height;
    final bool? effectivePortrait = isPortrait ?? _lastIsPortrait ?? (rawW < rawH ? true : null);
    final bool portraitDim = effectivePortrait ?? false;
    final finalWidth = portraitDim
        ? ((rawW > 0 && rawH > 0 ? (rawW < rawH ? rawW : rawH) : 1080) & ~1)
        : ((rawW > 0 && rawH > 0 ? (rawW > rawH ? rawW : rawH) : 1920) & ~1);
    final finalHeight = portraitDim
        ? ((rawW > 0 && rawH > 0 ? (rawW > rawH ? rawW : rawH) : 1920) & ~1)
        : ((rawW > 0 && rawH > 0 ? (rawW < rawH ? rawW : rawH) : 1080) & ~1);
    final finalFps = (config?.fps ?? fps).clamp(15, 60);
    final finalBitrate = config?.videoBitrate ?? videoBitrateBps;

    final effectiveStyle = initialState.style.name != ScoreboardThemeStyle.tvProBroadcast.name
        ? initialState.style
        : (config != null
            ? config.scoreboardStyle
            : ScoreboardThemeStyle.values.firstWhere(
                (s) => s.name == _lastStyle,
                orElse: () => ScoreboardThemeStyle.tvProBroadcast,
              ));
    _lastStyle = effectiveStyle.name;
    final map = initialState.toMap();
    map['anchorPosition'] = _lastAnchorPosition;
    map['style'] = effectiveStyle.name;
    map['scoreboardStyle'] = effectiveStyle.name;
    _lastDataMap = Map<String, dynamic>.from(map);

    return startStream(
      rtmpUrl,
      finalWidth,
      finalHeight,
      finalBitrate,
      finalFps,
      streamKey: streamKey,
      scoreboardData: map,
      isPortrait: effectivePortrait,
    );
  }

  Future<void> updateScoreboard(
    VolleyballScoreboardState state, {
    bool force = false,
  }) async {
    String effectiveClock = state.matchClock;
    if (effectiveClock.isNotEmpty) {
      _lastMatchClock = effectiveClock;
    } else if (_lastMatchClock.isNotEmpty) {
      effectiveClock = _lastMatchClock;
    }
    _lastShowMatchClock = state.showMatchClock;

    final effectiveStyle = state.style.name != ScoreboardThemeStyle.tvProBroadcast.name
        ? state.style
        : ScoreboardThemeStyle.values.firstWhere(
            (s) => s.name == _lastStyle,
            orElse: () => ScoreboardThemeStyle.tvProBroadcast,
          );
    var effectiveState = state.style == effectiveStyle
        ? state
        : state.copyWith(style: effectiveStyle);
    if (effectiveState.matchClock != effectiveClock) {
      effectiveState = effectiveState.copyWith(matchClock: effectiveClock);
    }

    if (!force && _lastState == effectiveState) return;
    _lastState = effectiveState;
    _lastStyle = effectiveStyle.name;
    final map = effectiveState.toMap();
    map['anchorPosition'] = effectiveState.anchorPosition.name;
    map['style'] = effectiveStyle.name;
    map['scoreboardStyle'] = effectiveStyle.name;
    await updateScoreboardData(map, force: force);
  }

  Future<void> updateScoreboardOverlayBitmap({
    required Uint8List bytes,
    required int width,
    required int height,
    String? anchorPosition,
  }) async {
    if (bytes.isEmpty) return;
    final safeWidth = width > 0 ? width : 360;
    final safeHeight = height > 0 ? height : 76;
    final safeAnchor =
        (anchorPosition != null && anchorPosition.trim().isNotEmpty)
        ? anchorPosition.trim()
        : _lastAnchorPosition;
    try {
      await _methodChannel.invokeMethod('updateScoreboardOverlayBitmap', {
        'bitmapBytes': bytes,
        'width': safeWidth,
        'height': safeHeight,
        'anchorPosition': safeAnchor,
      });
    } on PlatformException catch (e) {
      debugPrint(
        '[NativeStreamBurnerBridge] updateScoreboardOverlayBitmap error: ${e.message}',
      );
    }
  }

  Future<void> stopLiveStream() => stopStream();

  Future<void> switchCamera() async {
    try {
      await _methodChannel.invokeMethod('switchCamera');
    } on PlatformException catch (e) {
      debugPrint('[NativeStreamBurnerBridge] switchCamera error: ${e.message}');
    }
  }

  void dispose() {
    _reconnectTimer?.cancel();
    _eventSubscription?.cancel();
    _statusController.close();
    _eventController.close();
    _telemetryController.close();
  }
}
