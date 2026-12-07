import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volleylive/core/services/power_guard_service.dart';
import 'package:volleylive/core/utils/pairing_scheme_helper.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/data/repositories/p2p_connection_repository.dart';
import 'package:volleylive/domain/models/camera_config.dart';
import 'package:volleylive/domain/models/connection_state.dart';
import 'package:volleylive/domain/models/scoreboard_burn_in_state.dart';
import 'package:volleylive/domain/models/streaming_config.dart';

class P2PConnectionProvider extends ChangeNotifier {
  static const String _kSelectedRoleKey = 'p2p_selected_device_role';
  final IP2PConnectionRepository _repository;

  DeviceRole _currentRole = DeviceRole.singlePhoneAllInOne;
  CameraConnectionState _connectionState = CameraConnectionState.disconnected;
  StreamHealthMetrics _healthMetrics = const StreamHealthMetrics();

  String _pairingCode = '';
  String _hostAddress = '127.0.0.1';
  int _serverPort = 8080;
  bool _isHost = false;
  int _clientCount = 0;

  final ValueNotifier<Uint8List?> videoFrameNotifier =
      ValueNotifier<Uint8List?>(null);
  Uint8List? _currentVideoFrame;
  DateTime? _lastVideoFrameAt;
  bool _isCameraConnected = false;
  bool _isCameraStreaming = false;
  String _remoteDeviceName = 'Realme';
  DateTime? _streamStartedAt;
  String? _streamStatusError;
  bool _hasStreamTimeout = false;

  ScoreUpdatePayload? _lastReceivedScore;
  CameraControlPayload? _lastReceivedCameraControl;
  bool? _lastReceivedRecorderTrigger;
  PhoneAStatusSyncPayload? _phoneAStatus;
  StreamConfig? _lastReceivedStreamConfig;
  final StreamController<P2PMessage> _remoteCommandsController =
      StreamController<P2PMessage>.broadcast();

  StreamSubscription? _stateSub;
  StreamSubscription? _healthSub;
  StreamSubscription? _msgSub;
  StreamSubscription? _videoSub;
  StreamSubscription? _clientCountSub;

  P2PConnectionProvider({IP2PConnectionRepository? repository})
    : _repository = repository ?? P2PConnectionRepository() {
    _initListeners();
    _loadPersistedRole();
  }

  Future<void> _loadPersistedRole() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedRoleName = prefs.getString(_kSelectedRoleKey);
      if (savedRoleName != null && savedRoleName.isNotEmpty) {
        for (final role in DeviceRole.values) {
          if (role.name == savedRoleName || role.idName == savedRoleName) {
            _currentRole = role;
            notifyListeners();
            break;
          }
        }
      }
    } catch (e) {
      debugPrint('[P2PConnectionProvider] Failed to load persisted role: $e');
    }
  }

  DeviceRole get currentRole => _currentRole;
  CameraConnectionState get connectionState => _connectionState;
  StreamHealthMetrics get healthMetrics => _healthMetrics;
  String get pairingCode => _pairingCode;
  String get hostAddress => _hostAddress;
  int get serverPort => _serverPort;
  String get pairingUri => PairingSchemeHelper.buildUri(
    host: _hostAddress,
    port: _serverPort,
    code: _pairingCode,
  );
  bool get isHost => _isHost;
  int get clientCount => _clientCount;
  Uint8List? get currentVideoFrame => _currentVideoFrame;
  bool get isCameraConnected => _isCameraConnected;
  bool get isCameraStreaming => _isCameraStreaming;
  String get remoteDeviceName => _remoteDeviceName;
  DateTime? get streamStartedAt => _streamStartedAt;
  String? get streamStatusError => _streamStatusError;
  bool get hasStreamTimeout => _hasStreamTimeout;
  bool get hasFreshVideoFrame =>
      _currentVideoFrame != null &&
      _lastVideoFrameAt != null &&
      DateTime.now().difference(_lastVideoFrameAt!) <=
          const Duration(seconds: 2);
  Stream<Uint8List> get incomingVideoFrames => _repository.incomingVideoFrames;
  bool get hasActiveVideoStream =>
      _currentVideoFrame != null &&
      _connectionState == CameraConnectionState.connected;
  ScoreUpdatePayload? get lastReceivedScore => _lastReceivedScore;
  CameraControlPayload? get lastReceivedCameraControl =>
      _lastReceivedCameraControl;
  bool? get lastReceivedRecorderTrigger => _lastReceivedRecorderTrigger;
  PhoneAStatusSyncPayload? get phoneAStatus => _phoneAStatus;
  StreamConfig? get lastReceivedStreamConfig => _lastReceivedStreamConfig;
  bool get isRemoteStreamLive =>
      _phoneAStatus?.isStreaming == true ||
      _phoneAStatus?.streamingState == 'live';
  bool get isRemoteStreamConnecting =>
      _phoneAStatus?.streamingState == 'connecting' ||
      _phoneAStatus?.streamingState == 'preparing' ||
      _phoneAStatus?.streamingState == 'reconnecting';
  Stream<P2PMessage> get remoteCommandsStream =>
      _remoteCommandsController.stream;
  bool get isSinglePhoneMode =>
      _currentRole == DeviceRole.singlePhoneAllInOne ||
      _currentRole == DeviceRole.none;
  bool get isDuoControllerMode =>
      !isSinglePhoneMode && _currentRole != DeviceRole.cameraPhoneA;

  Future<void> selectRole(DeviceRole role) async {
    _currentRole = role;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kSelectedRoleKey, role.name);
    } catch (e) {
      debugPrint('[P2PConnectionProvider] Failed to persist role: $e');
    }
  }

  void setRemoteDeviceName(String name) {
    _remoteDeviceName = name;
    notifyListeners();
  }

  void _initListeners() {
    _stateSub = _repository.connectionStateStream.listen((state) {
      _connectionState = state;
      if (state != CameraConnectionState.connected) {
        _currentVideoFrame = null;
        videoFrameNotifier.value = null;
        _lastVideoFrameAt = null;
        _isCameraConnected = false;
        _isCameraStreaming = false;
      }
      notifyListeners();
    });

    _healthSub = _repository.healthMetricsStream.listen((metrics) {
      _healthMetrics = metrics;
      notifyListeners();
    });

    _msgSub = _repository.incomingMessagesStream.listen((msg) {
      _handleIncomingMessage(msg);
    });

    _videoSub = _repository.incomingVideoFrames.listen((frame) {
      final wasFirstFrame = _currentVideoFrame == null;
      _currentVideoFrame = frame;
      _lastVideoFrameAt = DateTime.now();
      _isCameraConnected = true;
      _isCameraStreaming = true;
      _hasStreamTimeout = false;
      _streamStatusError = null;
      videoFrameNotifier.value = frame;
      if (wasFirstFrame) {
        notifyListeners();
      }
    });

    _clientCountSub = _repository.clientCountStream.listen((count) {
      _clientCount = count;
      notifyListeners();
    });
  }

  void _handleIncomingMessage(P2PMessage msg) {
    switch (msg.type) {
      case P2PMessageType.syncState:
        final status = msg.payload['status'] as String? ?? '';
        if (status == 'connected' || status == 'ready' || status == 'streaming') {
          _isCameraConnected = true;
          if (status == 'streaming') _isCameraStreaming = true;
          final dev = msg.payload['deviceName'] as String?;
          if (dev != null && dev.isNotEmpty) _remoteDeviceName = dev;
          debugPrint('[P2P Handshake] syncState acknowledged from ${msg.senderRole} (device: $_remoteDeviceName, status: $status)');
          notifyListeners();
        }
        break;
      case P2PMessageType.cameraConnected:
        _isCameraConnected = true;
        final dev = msg.payload['deviceName'] as String?;
        if (dev != null && dev.isNotEmpty) _remoteDeviceName = dev;
        debugPrint('[P2P Handshake] cameraConnected received from ${msg.senderRole} (device: $_remoteDeviceName)');
        notifyListeners();
        break;
      case P2PMessageType.streamStarted:
        _isCameraConnected = true;
        _isCameraStreaming = true;
        _streamStartedAt = DateTime.now();
        _hasStreamTimeout = false;
        _streamStatusError = null;
        final dev = msg.payload['deviceName'] as String?;
        if (dev != null && dev.isNotEmpty) _remoteDeviceName = dev;
        debugPrint('[P2P Handshake] streamStarted acknowledged from $_remoteDeviceName (${msg.payload['width']}x${msg.payload['height']} @ ${msg.payload['fps']}fps)');
        notifyListeners();
        break;
      case P2PMessageType.streamStopped:
        _isCameraStreaming = false;
        debugPrint('[P2P Handshake] streamStopped from $_remoteDeviceName: ${msg.payload['reason']}');
        notifyListeners();
        break;
      case P2PMessageType.scoreUpdate:
        _lastReceivedScore = ScoreUpdatePayload.fromMap(msg.payload);
        notifyListeners();
        break;
      case P2PMessageType.cameraControl:
        _lastReceivedCameraControl = CameraControlPayload.fromMap(msg.payload);
        if (!_remoteCommandsController.isClosed) {
          _remoteCommandsController.add(msg);
        }
        notifyListeners();
        break;
      case P2PMessageType.recorderControl:
        _lastReceivedRecorderTrigger = msg.payload['isRecording'] as bool?;
        if (!_remoteCommandsController.isClosed) {
          _remoteCommandsController.add(msg);
        }
        notifyListeners();
        break;
      case P2PMessageType.updateCameraConfig:
      case P2PMessageType.commandRecording:
      case P2PMessageType.commandStream:
      case P2PMessageType.updateOverlayConfig:
        if (!_remoteCommandsController.isClosed) {
          _remoteCommandsController.add(msg);
        }
        notifyListeners();
        break;
      case P2PMessageType.updateStreamConfig:
        _lastReceivedStreamConfig = StreamConfig.fromMap(msg.payload);
        if (!_remoteCommandsController.isClosed) {
          _remoteCommandsController.add(msg);
        }
        notifyListeners();
        break;
      case P2PMessageType.phoneAStatusSync:
        _phoneAStatus = PhoneAStatusSyncPayload.fromMap(msg.payload);
        if (_phoneAStatus!.errorMessage != null &&
            _phoneAStatus!.errorMessage!.isNotEmpty) {
          _streamStatusError = _phoneAStatus!.errorMessage;
        } else {
          _streamStatusError = null;
        }
        notifyListeners();
        break;
      default:
        break;
    }
  }

  /// Hostowanie sesji (np. Phone A jako kamera nadająca lub Phone B)
  Future<void> hostSession({
    required String pairingCode,
    DeviceRole role = DeviceRole.scorerPhoneB,
    int port = 8080,
  }) async {
    _pairingCode = pairingCode;
    _serverPort = port;
    _isHost = true;
    _currentRole = role;
    await PowerGuardService.startBroadcastGuard(
      withCameraMic: role == DeviceRole.cameraPhoneA,
      title: 'VolleyLive P2P — Serwer sterowania',
      subtitle: 'Utrzymywanie ciągłego połączenia między urządzeniami',
    );
    await _repository.hostMatchSession(
      pairingCode: pairingCode,
      role: _currentRole.idName,
      port: port,
    );
    _hostAddress = _repository.hostAddress ?? '127.0.0.1';
    notifyListeners();
  }

  /// Dołączanie do hosta (np. Phone B łączy się z kamerą Phone A lub odwrotnie)
  Future<void> joinSession({
    required String hostAddress,
    required String pairingCode,
    DeviceRole role = DeviceRole.cameraPhoneA,
    int port = 8080,
  }) async {
    _hostAddress = hostAddress;
    _pairingCode = pairingCode;
    _serverPort = port;
    _isHost = false;
    _currentRole = role;
    await PowerGuardService.startBroadcastGuard(
      withCameraMic: role == DeviceRole.cameraPhoneA,
      title: 'VolleyLive P2P — Połączenie z kontrolerem',
      subtitle: 'Ochrona ciągłości sterowania i transmisji meczu',
    );
    await _repository.joinMatchSession(
      hostAddress: hostAddress,
      pairingCode: pairingCode,
      role: _currentRole.idName,
      port: port,
    );
    notifyListeners();
  }

  /// Dołączanie na podstawie sparsowanych danych kodu QR
  Future<void> joinWithPairingData(
    PairingData data, {
    DeviceRole role = DeviceRole.cameraPhoneA,
  }) {
    return joinSession(
      hostAddress: data.host,
      pairingCode: data.code,
      role: role,
      port: data.port,
    );
  }

  /// Rozsyłanie klatki wideo na żywo (z Phone A)
  void broadcastVideoFrame(Uint8List frameBytes) {
    _repository.sendVideoFrame(frameBytes);
  }

  /// Wysłanie aktualizacji wyniku do sparowanego telefonu
  Future<void> broadcastScore(ScoreUpdatePayload scorePayload) async {
    await _repository.sendScoreUpdate(scorePayload, role: _currentRole.idName);
  }

  /// Wysłanie polecenia zmiany parametrów kamery do Phone A
  Future<void> sendCameraCommand(CameraControlPayload cameraPayload) async {
    await _repository.sendCameraControl(
      cameraPayload,
      role: _currentRole.idName,
    );
  }

  /// Wysłanie polecenia start/stop nagrywania Master REC do Phone A
  Future<void> sendRecorderTrigger({
    required bool isRecording,
    String? matchId,
  }) async {
    await _repository.sendRecorderControl(
      isRecording: isRecording,
      role: _currentRole.idName,
      matchId: matchId,
    );
  }

  /// Wysłanie pełnej konfiguracji kamery (rozdzielczość, FPS, zoom, ekspozycja, fokus, obiektyw) do Phone A
  Future<void> sendUpdateCameraConfig(
    CameraConfig config, {
    bool switchLensDirection = false,
    bool switchCameraLensDirection = false,
    bool? torchOn,
  }) async {
    final msg = P2PMessage.updateCameraConfig(
      senderRole: _currentRole.idName,
      config: config,
      switchLensDirection: switchLensDirection || switchCameraLensDirection,
      switchCameraLensDirection: switchLensDirection || switchCameraLensDirection,
      torchOn: torchOn,
    );
    await _repository.sendCustomCommand(msg);
  }

  /// Wysłanie zdalnej komendy nagrywania (start / stop) na Phone A
  Future<void> sendCommandRecording({
    required String action,
    String? recordingType,
    String? storageFolder,
    CameraConfig? cameraConfig,
  }) async {
    final msg = P2PMessage.commandRecording(
      senderRole: _currentRole.idName,
      action: action,
      recordingType: recordingType,
      storageFolder: storageFolder,
      cameraConfig: cameraConfig,
    );
    await _repository.sendCustomCommand(msg);
  }

  /// Wysłanie konfiguracji strumienia RTMP (URL, klucz YouTube, bitrate, rozdzielczość, FPS, audio) do Phone A
  Future<void> sendUpdateStreamConfig(StreamingConfig config) async {
    final msg = P2PMessage.updateStreamConfig(
      senderRole: _currentRole.idName,
      config: config,
    );
    await _repository.sendCustomCommand(msg);
  }

  /// Wysłanie zdalnej komendy start/stop transmisji RTMP Live na Phone A
  Future<void> sendCommandStream({
    required String action,
    StreamingConfig? config,
  }) async {
    final msg = P2PMessage.commandStream(
      senderRole: _currentRole.idName,
      action: action,
      config: config,
    );
    await _repository.sendCustomCommand(msg);
  }

  /// Wysłanie konfiguracji nakładki tablicy wyników (widoczność, pozycja, skala, motyw) do Phone A
  Future<void> sendUpdateOverlayConfig(
    ScoreboardBurnInState overlayState, {
    bool? useThreeLetterAcronyms,
    bool? showServeIndicator,
    bool? showTimeoutCountdown,
  }) async {
    final msg = P2PMessage.updateOverlayConfig(
      senderRole: _currentRole.idName,
      overlayState: overlayState,
      useThreeLetterAcronyms: useThreeLetterAcronyms,
      showServeIndicator: showServeIndicator,
      showTimeoutCountdown: showTimeoutCountdown,
    );
    await _repository.sendCustomCommand(msg);
  }

  /// Wysłanie zwrotnego raportu statusu z Phone A do Phone B
  Future<void> sendPhoneAStatusSync(PhoneAStatusSyncPayload status) async {
    _phoneAStatus = status;
    final msg = P2PMessage.phoneAStatusSync(
      senderRole: _currentRole.idName,
      statusPayload: status,
    );
    await _repository.sendCustomCommand(msg);
  }

  /// Wysłanie żądania synchronizacji stanu sesji (lub odświeżenia połączenia)
  Future<void> sendSyncState([Map<String, dynamic>? statePayload]) async {
    final msg = P2PMessage.syncState(
      senderRole: _currentRole.idName,
      state: statePayload ?? {'timestamp': DateTime.now().millisecondsSinceEpoch},
    );
    await _repository.sendCustomCommand(msg);
  }

  /// Wysłanie powiadomienia o połączeniu kamery (handshake z Phone A do Phone B)
  Future<void> notifyCameraConnected({
    required String deviceName,
    Map<String, dynamic>? metadata,
  }) async {
    _isCameraConnected = true;
    _remoteDeviceName = deviceName;
    final msg = P2PMessage.cameraConnected(
      senderRole: _currentRole.idName,
      deviceName: deviceName,
      metadata: metadata,
    );
    await _repository.sendCustomCommand(msg);
    notifyListeners();
  }

  /// Wysłanie powiadomienia o rozpoczęciu publikowania strumienia wideo (Phone A -> Phone B)
  Future<void> notifyStreamStarted({
    required String deviceName,
    int? width,
    int? height,
    int? fps,
  }) async {
    _isCameraConnected = true;
    _isCameraStreaming = true;
    _streamStartedAt = DateTime.now();
    _remoteDeviceName = deviceName;
    _hasStreamTimeout = false;
    _streamStatusError = null;
    final msg = P2PMessage.streamStarted(
      senderRole: _currentRole.idName,
      deviceName: deviceName,
      width: width,
      height: height,
      fps: fps,
    );
    await _repository.sendCustomCommand(msg);
    notifyListeners();
  }

  /// Wysłanie powiadomienia o zatrzymaniu strumienia
  Future<void> notifyStreamStopped({String? reason}) async {
    _isCameraStreaming = false;
    final msg = P2PMessage.streamStopped(
      senderRole: _currentRole.idName,
      reason: reason,
    );
    await _repository.sendCustomCommand(msg);
    notifyListeners();
  }

  /// Oznacza timeout oczekiwania na strumień z kamery
  void setStreamTimeout(bool timedOut, [String? errorMessage]) {
    _hasStreamTimeout = timedOut;
    _streamStatusError = errorMessage;
    notifyListeners();
  }

  /// Resetuje flagę timeoutu
  void clearStreamTimeout() {
    _hasStreamTimeout = false;
    _streamStatusError = null;
    notifyListeners();
  }

  @visibleForTesting
  void setConnectionStateForTesting(CameraConnectionState state) {
    _connectionState = state;
    notifyListeners();
  }

  Future<void> disconnect() async {
    await _repository.disconnect();
    await PowerGuardService.stopBroadcastGuard();
    _isHost = false;
    _currentVideoFrame = null;
    videoFrameNotifier.value = null;
    _lastVideoFrameAt = null;
    _isCameraConnected = false;
    _isCameraStreaming = false;
    _hasStreamTimeout = false;
    _streamStatusError = null;
    _clientCount = 0;
    _connectionState = CameraConnectionState.disconnected;
    notifyListeners();
  }

  /// Bezpieczne przejście z trybu Dual (P2P) na Solo (Single Phone):
  /// rozłącza gniazdo P2P, czyści bufory wideo i ustawia rolę pojedynczego smartfona.
  Future<void> switchToSoloMode() async {
    await disconnect();
    await selectRole(DeviceRole.singlePhoneAllInOne);
  }

  /// Przejście na tryb Dual (Phone B - Scorer / Pilot):
  Future<void> switchToDualMode({DeviceRole role = DeviceRole.scorerPhoneB}) async {
    await selectRole(role);
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _healthSub?.cancel();
    _msgSub?.cancel();
    _videoSub?.cancel();
    _clientCountSub?.cancel();
    _remoteCommandsController.close();
    videoFrameNotifier.dispose();
    _repository.disconnect();
    unawaited(PowerGuardService.stopBroadcastGuard());
    super.dispose();
  }
}
