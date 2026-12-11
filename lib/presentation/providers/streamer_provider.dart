import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:volleylive/core/security/secure_storage_service.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/domain/models/connection_state.dart';
import 'package:volleylive/domain/models/match_session.dart';
import 'package:volleylive/domain/models/recording_result.dart';
import 'package:volleylive/domain/models/scoreboard_burn_in_state.dart';
import 'package:volleylive/domain/models/score_event.dart';
import 'package:volleylive/domain/models/streaming_config.dart';
import 'package:volleylive/domain/services/native_stream_burner_bridge.dart';
import 'package:volleylive/domain/services/recording_service.dart';
import 'package:volleylive/domain/services/streaming_service.dart';
import 'package:volleylive/domain/services/video_transport_service.dart';

class StreamerProvider extends ChangeNotifier {
  final VideoTransportService _transportService = VideoTransportService();
  final StreamingService _streamingService = StreamingService();
  final RecordingService _recordingService = RecordingService();

  CameraConnectionState _cameraLinkState = CameraConnectionState.disconnected;
  StreamingState _streamingState = StreamingState.idle;
  String? _streamingOverrideError;
  RecordingState _programRecState = RecordingState.idle;
  Duration _programRecDuration = Duration.zero;
  StreamHealthMetrics _healthMetrics = const StreamHealthMetrics();

  StreamConfig _config = const StreamConfig();
  StreamingDestination _destination = const StreamingDestination();
  ScoreboardThemeStyle _scoreboardStyle = ScoreboardThemeStyle.tvProBroadcast;
  bool _useThreeLetterAcronyms = false;
  bool _showServeIndicator = true;
  bool _showTimeoutCountdown = true;
  bool _isOverlayVisible = true;
  double _overlayScale = 1.0;
  String _maskedStreamKey = 'Brak klucza';

  StreamTelemetry _telemetry = StreamTelemetry(timestamp: DateTime.now());
  StreamTelemetry get telemetry => _telemetry;
  int get currentBitrateKbps => _telemetry.bitrateKbps;
  int get currentFps => _telemetry.fps;
  int get droppedFrames => _telemetry.droppedFrames;
  double get jitterMs => _telemetry.jitterMs;

  StreamerProvider() {
    _initListeners();
    _loadSavedConfiguration();
  }

  CameraConnectionState get cameraLinkState => _cameraLinkState;
  StreamingState get streamingState => _streamingState;
  RecordingState get programRecState => _programRecState;
  Duration get programRecDuration => _programRecDuration;
  MasterRecordingResult? get lastProgramRecordingResult =>
      _recordingService.lastRecordingResult;
  String? get programRecordingErrorMessage =>
      _programRecordingOverrideError ?? _recordingService.lastErrorMessage;
  String? get streamingErrorMessage =>
      _streamingOverrideError ?? _streamingService.lastErrorMessage;
  RecordingService get recordingService => _recordingService;
  StreamHealthMetrics get healthMetrics => _healthMetrics;
  StreamConfig get config => _config;
  StreamingDestination get destination => _destination;
  ScoreboardThemeStyle get scoreboardStyle => _scoreboardStyle;
  ScoreboardAnchorPosition get scoreboardAnchorPosition => _config.anchorPosition;
  bool get useThreeLetterAcronyms => _useThreeLetterAcronyms;
  bool get showServeIndicator => _showServeIndicator;
  bool get showTimeoutCountdown => _showTimeoutCountdown;
  bool get isOverlayVisible => _isOverlayVisible;
  double get overlayScale => _overlayScale;
  bool get isAudioMuted => _config.isAudioMuted;
  String get maskedStreamKey => _maskedStreamKey;

  void _initListeners() {
    _transportService.connectionStateStream.listen((state) {
      _cameraLinkState = state;
      notifyListeners();
    });

    _transportService.healthMetricsStream.listen((metrics) {
      _healthMetrics = metrics;
      notifyListeners();
    });

    _streamingService.streamingStateStream.listen((state) {
      _streamingState = state;
      notifyListeners();
    });

    _streamingService.telemetryStream.listen((telemetry) {
      _telemetry = telemetry;
      notifyListeners();
    });

    _recordingService.recordingStateStream.listen((state) {
      _programRecState = state;
      notifyListeners();
    });

    _recordingService.durationStream.listen((duration) {
      _programRecDuration = duration;
      notifyListeners();
    });
  }

  Future<void> _loadSavedConfiguration() async {
    try {
      final loaded = await StreamConfig.loadFromPreferences();
      _config = loaded;
      _destination = loaded.toStreamingDestination();
      _scoreboardStyle = loaded.scoreboardStyle;
      if (_config.credentialReference.isNotEmpty) {
        _maskedStreamKey = SecureStorageService.maskCredential(
          _config.credentialReference,
        );
      }
      notifyListeners();
    } catch (e) {
      debugPrint('[StreamerProvider] Error loading saved config: $e');
    }
  }

  Future<void> startHostPairing(String pairingCode) async {
    await _transportService.startHostSignaling(pairingCode);
    await _transportService.connectToHost(pairingCode);
  }

  Future<void> saveStreamKey(String rawStreamKey) async {
    final trimmed = rawStreamKey.trim();
    if (trimmed.isEmpty) {
      await clearStreamKey();
      return;
    }
    final existingRef = _config.credentialReference.trim();
    final ref = await SecureStorageService.storeCredential(
      credentialValue: trimmed,
      preferredRef: existingRef.isNotEmpty ? existingRef : null,
    );
    _config = _config.copyWith(
      credentialReference: ref,
      streamKey: '',
    );
    _destination = _destination.copyWith(credentialReference: ref);
    _maskedStreamKey = SecureStorageService.maskCredential(ref);
    await _config.saveToPreferences();
    notifyListeners();
  }

  Future<void> clearStreamKey() async {
    final existingRef = _config.credentialReference.trim();
    if (existingRef.isNotEmpty) {
      await SecureStorageService.deleteCredential(existingRef);
    }
    _config = _config.copyWith(
      credentialReference: '',
      streamKey: '',
    );
    _destination = _destination.copyWith(credentialReference: '');
    _maskedStreamKey = 'Brak klucza';
    await _config.saveToPreferences();
    notifyListeners();
  }

  /// Atomowo zapisuje punkt docelowy RTMPS oraz jednorazowy klucz strumienia
  /// pobrany z YouTube Live Streaming API bezpośrednio w sprzętowym Keystore.
  Future<void> applyYouTubeBroadcastTarget({
    required String serverUrl,
    required String streamKey,
  }) async {
    final trimmedUrl = serverUrl.trim();
    final trimmedKey = streamKey.trim();
    if (trimmedUrl.isEmpty || trimmedKey.isEmpty) return;

    final existingRef = _config.credentialReference.trim();
    final ref = await SecureStorageService.storeCredential(
      credentialValue: trimmedKey,
      preferredRef: existingRef.isNotEmpty ? existingRef : null,
    );
    _config = _config.copyWith(
      serverUrl: trimmedUrl,
      credentialReference: ref,
      streamKey: '',
    );
    _destination = _config.toStreamingDestination();
    _maskedStreamKey = SecureStorageService.maskCredential(ref);
    await _config.saveToPreferences();
    notifyListeners();
  }

  void updateStreamConfig(StreamConfig config) {
    final oldFps = _config.fps;
    final oldWidth = _config.width;
    final oldHeight = _config.height;
    final oldBitrate = _config.videoBitrate;
    final oldAudioMuted = _config.isAudioMuted;
    _config = config;
    _destination = config.toStreamingDestination();
    _scoreboardStyle = config.scoreboardStyle;
    if (config.streamKey.trim().isNotEmpty) {
      _maskedStreamKey = SecureStorageService.maskCredential(config.streamKey.trim());
    } else if (config.credentialReference.isNotEmpty) {
      _maskedStreamKey = SecureStorageService.maskCredential(config.credentialReference);
    }
    unawaited(config.saveToPreferences());
    if (oldAudioMuted != config.isAudioMuted) {
      _streamingService.setAudioMuted(config.isAudioMuted);
    }
    if ((oldFps != config.fps ||
            oldWidth != config.width ||
            oldHeight != config.height ||
            oldBitrate != config.videoBitrate) &&
        (_streamingState == StreamingState.live ||
            _streamingState == StreamingState.connecting ||
            _streamingState == StreamingState.reconnecting)) {
      unawaited(_streamingService.reconfigureStream(config));
    }
    notifyListeners();
  }

  void setServerUrl(String url) {
    if (url.trim().isEmpty) return;
    _config = _config.copyWith(serverUrl: url.trim());
    _destination = _destination.copyWith(serverUrl: url.trim());
    unawaited(_config.saveToPreferences());
    notifyListeners();
  }

  void selectPreset(YouTubeLivePreset preset) {
    final oldFps = _config.fps;
    final oldWidth = _config.width;
    final oldHeight = _config.height;
    final oldBitrate = _config.videoBitrate;
    _config = StreamConfig.fromPreset(
      preset,
      serverUrl: _config.serverUrl,
      streamKey: _config.streamKey,
      credentialReference: _config.credentialReference,
      isLocalProgramRecordingEnabled: _config.isLocalProgramRecordingEnabled,
      anchorPosition: _config.anchorPosition,
      scoreboardStyle: _scoreboardStyle,
    );
    _destination = _config.toStreamingDestination();
    unawaited(_config.saveToPreferences());
    if ((oldFps != _config.fps ||
            oldWidth != _config.width ||
            oldHeight != _config.height ||
            oldBitrate != _config.videoBitrate) &&
        (_streamingState == StreamingState.live ||
            _streamingState == StreamingState.connecting ||
            _streamingState == StreamingState.reconnecting)) {
      unawaited(_streamingService.reconfigureStream(_config));
    }
    notifyListeners();
  }

  Future<bool> reconfigureFps(int fps) async {
    final updated = _config.copyWith(fps: fps);
    updateStreamConfig(updated);
    return await _streamingService.reconfigureFps(fps);
  }

  void updateDestination(StreamingDestination destination) {
    _destination = destination;
    _config = destination.toStreamConfig();
    unawaited(_config.saveToPreferences());
    notifyListeners();
  }

  Future<Map<String, dynamic>> validateHardwareCapabilities() async {
    return await _streamingService.nativeBridge.validateEncoderCapabilities();
  }

  void setScoreboardStyle(ScoreboardThemeStyle style) {
    _scoreboardStyle = style;
    _config = _config.copyWith(scoreboardStyle: style);
    unawaited(_config.saveToPreferences());
    _streamingService.setScoreboardStyle(style);
    if (_currentSession != null) {
      updateMatchSession(_currentSession!);
    }
    notifyListeners();
  }

  void setScoreboardAnchorPosition(ScoreboardAnchorPosition position) {
    _config = _config.copyWith(anchorPosition: position);
    unawaited(_config.saveToPreferences());
    _streamingService.setScoreboardPosition(position);
    notifyListeners();
  }

  void toggleServeIndicator(bool value) {
    _showServeIndicator = value;
    notifyListeners();
  }

  void toggleTimeoutCountdown(bool value) {
    _showTimeoutCountdown = value;
    notifyListeners();
  }

  void toggleThreeLetterAcronyms(bool value) {
    _useThreeLetterAcronyms = value;
    if (_currentSession != null) {
      updateMatchSession(_currentSession!);
    }
    notifyListeners();
  }

  void toggleOverlayVisibility(bool value) {
    _isOverlayVisible = value;
    _streamingService.setOverlayVisibility(value);
    if (_currentSession != null) {
      updateMatchSession(_currentSession!);
    }
    notifyListeners();
  }

  void setOverlayScale(double scale) {
    _overlayScale = scale.clamp(0.5, 1.8);
    _streamingService.setOverlayScale(_overlayScale);
    if (_currentSession != null) {
      updateMatchSession(_currentSession!);
    }
    notifyListeners();
  }

  void toggleAudioMuted(bool muted) {
    _config = _config.copyWith(isAudioMuted: muted);
    unawaited(_config.saveToPreferences());
    _streamingService.setAudioMuted(muted);
    notifyListeners();
  }

  ScoreboardBurnInState buildOverlayBurnInState(MatchSession session) {
    return VolleyballScoreboardState.fromMatchSession(
      session,
      anchorPosition: _config.anchorPosition,
      matchClock: _lastMatchClock,
      showMatchClock: _showMatchClock,
      useShortNames: _useThreeLetterAcronyms,
      style: _scoreboardStyle,
      isOverlayVisible: _isOverlayVisible,
      scale: _overlayScale,
    );
  }

  void applyRemoteOverlayConfig(
    ScoreboardBurnInState overlayState, {
    bool? useThreeLetterAcronyms,
    bool? showServeIndicator,
    bool? showTimeoutCountdown,
  }) {
    _scoreboardStyle = overlayState.style;
    _isOverlayVisible = overlayState.isOverlayVisible;
    _overlayScale = overlayState.scale.clamp(0.5, 1.8);
    if (useThreeLetterAcronyms != null) {
      _useThreeLetterAcronyms = useThreeLetterAcronyms;
    }
    if (showServeIndicator != null) {
      _showServeIndicator = showServeIndicator;
    }
    if (showTimeoutCountdown != null) {
      _showTimeoutCountdown = showTimeoutCountdown;
    }
    _config = _config.copyWith(
      anchorPosition: overlayState.anchorPosition,
      scoreboardStyle: overlayState.style,
    );
    unawaited(_config.saveToPreferences());
    _streamingService.setScoreboardPosition(overlayState.anchorPosition);
    _streamingService.setScoreboardStyle(overlayState.style);
    _streamingService.setOverlayVisibility(_isOverlayVisible);
    _streamingService.setOverlayScale(_overlayScale);
    unawaited(
      _streamingService.nativeBridge.updateScoreboard(
        overlayState,
        force: true,
      ),
    );
    notifyListeners();
  }

  void syncFromPhoneAStatus(PhoneAStatusSyncPayload status) {
    bool changed = false;
    final hasLocalKey =
        _config.streamKey.trim().isNotEmpty ||
        _config.credentialReference.isNotEmpty;
    if (!hasLocalKey && status.hasStreamKey) {
      final incomingKey = status.streamKey?.trim() ?? '';
      if (incomingKey.isNotEmpty && _config.streamKey != incomingKey) {
        _config = _config.copyWith(streamKey: incomingKey);
        changed = true;
      }
      final incomingMasked = status.maskedStreamKey?.trim() ?? '';
      if (incomingMasked.isNotEmpty && _maskedStreamKey != incomingMasked) {
        _maskedStreamKey = incomingMasked;
        changed = true;
      } else if (_maskedStreamKey == 'Brak klucza') {
        _maskedStreamKey = 'Zapisany na Phone A';
        changed = true;
      }
    }
    if (status.isAudioMuted != null &&
        status.isAudioMuted != _config.isAudioMuted) {
      _config = _config.copyWith(isAudioMuted: status.isAudioMuted);
      changed = true;
    }
    if (changed) {
      notifyListeners();
    }
  }

  MatchSession? _currentSession;
  StreamSubscription? _scoreEventsSub;
  StreamSubscription? _matchSessionSub;
  StreamSubscription<String>? _matchClockSub;

  MatchSession? get currentSession => _currentSession;

  /// Podłącza strumień zdarzeń z MatchProvider do rejestracji na osi czasu nagrania i streamingu
  void attachMatchProvider(
    Stream<ScoreEvent> eventsStream, {
    MatchSession? currentSession,
    Stream<MatchSession>? sessionStream,
    Stream<String>? matchClockStream,
    String? initialMatchClock,
    bool initialShowMatchClock = false,
    bool Function()? isMatchClockVisible,
  }) {
    if (currentSession != null) {
      _currentSession = currentSession;
    }
    if (initialMatchClock != null && initialMatchClock.isNotEmpty) {
      _lastMatchClock = initialMatchClock;
    }
    _showMatchClock = initialShowMatchClock;
    _matchClockSub?.cancel();
    if (matchClockStream != null) {
      _matchClockSub = matchClockStream.listen((clockText) {
        if (clockText.isNotEmpty) {
          _lastMatchClock = clockText;
          final showClock = isMatchClockVisible?.call() ?? (clockText != '00:00');
          _showMatchClock = showClock;
          if (_currentSession != null) {
            updateMatchSession(
              _currentSession!,
              matchClock: clockText,
              showMatchClock: showClock,
            );
          }
        }
      });
    }
    _matchSessionSub?.cancel();
    if (sessionStream != null) {
      _matchSessionSub = sessionStream.listen((session) {
        updateMatchSession(session);
        if (_programRecState == RecordingState.recording) {
          _recordingService.recordTimelineEvent(
            eventType: 'scoreUpdate',
            session: session,
          );
        }
      });
    }
    _scoreEventsSub?.cancel();
    _scoreEventsSub = eventsStream.listen((event) {
      if (sessionStream == null) {
        if (_streamingState == StreamingState.live && _currentSession != null) {
          _streamingService.updateScoreboard(
            _currentSession!,
            anchorPosition: _config.anchorPosition,
            matchClock: _lastMatchClock,
            showMatchClock: _showMatchClock,
            useShortNames: _useThreeLetterAcronyms,
            style: _scoreboardStyle,
          );
        }
        if (_programRecState == RecordingState.recording && _currentSession != null) {
          _recordingService.recordTimelineEvent(
            eventType: event.type.name,
            session: _currentSession!,
          );
        }
      }
    });
  }

  String _lastMatchClock = '';
  String get lastMatchClock => _lastMatchClock;
  bool _showMatchClock = false;
  bool get showMatchClock => _showMatchClock;

  int? get previewTextureId => _streamingService.nativeBridge.previewTextureId;
  bool get isPortraitStream => _streamingService.nativeBridge.isPortraitStream;

  Future<int?> ensurePreviewTextureId() async {
    final id = await _streamingService.nativeBridge.ensurePreviewTextureId();
    if (id != null) {
      notifyListeners();
    }
    return id;
  }

  Future<void> updateStreamOrientation({required bool isPortrait}) async {
    await _streamingService.nativeBridge.updateOrientation(
      isPortrait: isPortrait,
    );
    notifyListeners();
  }

  void updateMatchSession(
    MatchSession session, {
    String? eventTag,
    String? matchClock,
    bool? showMatchClock,
  }) {
    _currentSession = session;
    if (matchClock != null && matchClock.isNotEmpty) {
      _lastMatchClock = matchClock;
    }
    if (showMatchClock != null) {
      _showMatchClock = showMatchClock;
    }
    if (_streamingState == StreamingState.live || _streamingState == StreamingState.connecting) {
      _streamingService.updateScoreboard(
        session,
        eventTag: eventTag,
        toastMessage: eventTag,
        anchorPosition: _config.anchorPosition,
        matchClock: _lastMatchClock,
        showMatchClock: _showMatchClock,
        useShortNames: _useThreeLetterAcronyms,
        style: _scoreboardStyle,
        isOverlayVisible: _isOverlayVisible,
        scale: _overlayScale,
      );
    }
  }

  Future<bool> toggleLiveStream({
    String? inputSource,
    MatchSession? matchSession,
    Stream<Uint8List>? composedFrameStream,
    Uint8List? initialProgramFrame,
    bool? isPortrait,
  }) async {
    _streamingOverrideError = null;
    if (matchSession != null) {
      _currentSession = matchSession;
    }
    if (_streamingState == StreamingState.live ||
        _streamingState == StreamingState.connecting ||
        _streamingState == StreamingState.reconnecting) {
      await _streamingService.stopLiveStream();
      notifyListeners();
      return false;
    } else {
      try {
        await _streamingService.nativeBridge.ensurePreviewTextureId();
        final started = await _streamingService.startLiveStreamWithConfig(
          _config,
          inputSource: inputSource ?? '',
          timeline: _recordingService.sessionTimeline,
          matchSession: matchSession ?? _currentSession,
          isPortrait: isPortrait,
          matchClock: _lastMatchClock,
          showMatchClock: _showMatchClock,
          useShortNames: _useThreeLetterAcronyms,
          isOverlayVisible: _isOverlayVisible,
          scale: _overlayScale,
        );
        notifyListeners();
        return started;
      } catch (e) {
        _streamingOverrideError =
            'Błąd inicjalizacji natywnego enkodera sprzętowego: $e';
        notifyListeners();
        return false;
      }
    }
  }

  String? _programRecordingOverrideError;

  Future<void> toggleProgramRecording({
    MatchSession? matchSession,
    Stream<Uint8List>? frameStream,
    Uint8List? initialFrame,
    bool isConnected = true,
    bool isSimulation = false,
    bool framesContainProgramComposition = false,
    double encodingBitrateMbps = 8.0,
    int encodingFps = 30,
    int encodingWidth = 1920,
    int encodingHeight = 1080,
  }) async {
    _programRecordingOverrideError = null;
    if (matchSession != null) {
      _currentSession = matchSession;
    }
    if (_programRecState == RecordingState.recording) {
      await _recordingService.stopRecording(
        finalSession: matchSession ?? _currentSession,
      );
      _programRecState = _recordingService.currentState;
      notifyListeners();
    } else {
      if (!isSimulation &&
          (!isConnected || (frameStream == null && initialFrame == null))) {
        _programRecordingOverrideError =
            'Brak aktywnego połączenia z kamerą Phone A lub brak odebranego obrazu wideo. Połącz urządzenia przed rozpoczęciem nagrywania.';
        _programRecState = RecordingState.failed;
        notifyListeners();
        return;
      }

      if (_programRecState != RecordingState.idle) {
        _recordingService.reset();
      }
      await _recordingService.startMasterRecording(
        isSimulation: isSimulation,
        remoteFrameStream: frameStream,
        initialFrame: initialFrame,
        remoteFrameExtension: framesContainProgramComposition ? 'png' : 'jpg',
        remoteFramesIncludeProgramOverlay: framesContainProgramComposition,
        encodingBitrateMbps: encodingBitrateMbps,
        encodingFps: encodingFps,
        encodingWidth: encodingWidth,
        encodingHeight: encodingHeight,
        recordingType: RecordingType.programWithScoreboard,
        initialSession: matchSession ?? _currentSession,
      );
      _programRecState = _recordingService.currentState;
      notifyListeners();
    }
  }

  Future<MasterRecordingResult?> moveLastProgramRecording(
    String targetFolder,
  ) async {
    final last = _recordingService.lastRecordingResult;
    if (last == null) return null;
    final updated = await _recordingService.storageService.moveRecording(
      currentResult: last,
      targetSubDirectory: targetFolder,
    );
    _recordingService.updateLastRecordingResult(updated);
    notifyListeners();
    return updated;
  }

  void simulateDisconnect() {
    _transportService.simulateConnectionDrop();
  }

  @override
  void dispose() {
    _scoreEventsSub?.cancel();
    _matchSessionSub?.cancel();
    _matchClockSub?.cancel();
    _transportService.dispose();
    _streamingService.dispose();
    _recordingService.dispose();
    super.dispose();
  }
}
