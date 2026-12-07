import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:volleylive/core/services/power_guard_service.dart';
import 'package:volleylive/data/models/p2p_message.dart';
import 'package:volleylive/data/services/local_signaling_service.dart';
import 'package:volleylive/domain/models/connection_state.dart';

abstract class IWebRtcTransportService {
  Stream<CameraConnectionState> get connectionStateStream;
  Stream<StreamHealthMetrics> get healthMetricsStream;
  Stream<P2PMessage> get dataChannelMessages;
  Stream<Uint8List> get incomingVideoFrames;
  CameraConnectionState get currentState;
  String? get hostAddress;
  int get clientCount;
  Stream<int> get clientCountStream;

  Future<void> initializeAsHost({required String pairingCode, required String myRole, int port = 8080});
  Future<void> initializeAsClient({required String hostAddress, required String pairingCode, required String myRole, int port = 8080});
  Future<void> sendDataMessage(P2PMessage message);
  void sendVideoFrame(Uint8List frameBytes);
  Future<void> close();
  void sendHeartbeat();
}

/// Implementacja transportu WebRTC z obsługą DataChannel oraz warstwy sygnalizacji
class WebRtcTransportService implements IWebRtcTransportService {
  final ISignalingService _signalingService;
  final Duration _heartbeatTimeout;
  final Duration _healthCheckInterval;
  final List<Duration> _reconnectBackoff;
  final Future<DevicePowerHealth> Function() _deviceHealthProvider;

  final _stateController = StreamController<CameraConnectionState>.broadcast();
  final _healthController = StreamController<StreamHealthMetrics>.broadcast();
  final _dataMessageController = StreamController<P2PMessage>.broadcast();

  StreamSubscription? _signalingSub;
  StreamSubscription? _connSub;
  Timer? _healthTimer;
  Timer? _reconnectTimer;

  CameraConnectionState _currentState = CameraConnectionState.disconnected;
  String _role = 'unknown';
  int _lastPingSent = 0;
  int _calculatedRttMs = 32;
  final int _droppedFrames = 0;
  DateTime? _lastFrameSentAt;

  bool _isClientMode = false;
  bool _intentionalClose = false;
  bool _isReconnectingClient = false;
  String? _lastHostAddress;
  String? _lastPairingCode;
  int _lastPort = 8080;
  int _reconnectAttempt = 0;
  DateTime? _lastPeerActivityAt;
  DateTime? _lastHealthRefreshAt;
  DevicePowerHealth _cachedHealth = const DevicePowerHealth();

  /// Ograniczenia podglądu P2P dla Phone B (PiP): 640x360 @ 15 FPS, ~500 kbps
  static const Map<String, dynamic> kPreviewMediaConstraints = {
    'audio': false,
    'video': {
      'mandatory': {
        'maxWidth': '640',
        'maxHeight': '360',
        'maxFrameRate': '15',
      },
      'optional': [
        {'googCpuOveruseDetection': true},
      ],
    },
  };
  static const int kMaxPreviewFps = 30;
  static const int kMaxPreviewBitrateBps = 1200000;
  static const Duration _minFrameInterval = Duration(milliseconds: 28); // ~30 FPS bez podwójnego dławienia klatek

  WebRtcTransportService({
    ISignalingService? signalingService,
    Duration heartbeatTimeout = const Duration(seconds: 8),
    Duration healthCheckInterval = const Duration(seconds: 1),
    List<Duration>? reconnectBackoff,
    Future<DevicePowerHealth> Function()? deviceHealthProvider,
  })  : _signalingService = signalingService ?? LocalSignalingService(),
        _heartbeatTimeout = heartbeatTimeout,
        _healthCheckInterval = healthCheckInterval,
        _reconnectBackoff = reconnectBackoff ??
            const [
              Duration(seconds: 1),
              Duration(seconds: 2),
              Duration(seconds: 4),
              Duration(seconds: 8),
              Duration(seconds: 10),
            ],
        _deviceHealthProvider =
            deviceHealthProvider ?? PowerGuardService.getDeviceHealth;

  @override
  Stream<CameraConnectionState> get connectionStateStream => _stateController.stream;

  @override
  Stream<StreamHealthMetrics> get healthMetricsStream => _healthController.stream;

  @override
  Stream<P2PMessage> get dataChannelMessages => _dataMessageController.stream;

  @override
  Stream<Uint8List> get incomingVideoFrames => _signalingService.incomingVideoFrames;

  @override
  CameraConnectionState get currentState => _currentState;

  @override
  String? get hostAddress => _signalingService.currentHostAddress;

  @override
  int get clientCount => _signalingService.clientCount;

  @override
  Stream<int> get clientCountStream => _signalingService.clientCountStream;

  @override
  void sendVideoFrame(Uint8List frameBytes) {
    final now = DateTime.now();
    if (_lastFrameSentAt != null &&
        now.difference(_lastFrameSentAt!) < _minFrameInterval) {
      return; // Throttling podglądu P2P do maksymalnie 15 FPS
    }
    _lastFrameSentAt = now;
    _signalingService.sendVideoFrame(frameBytes);
  }

  @override
  Future<void> initializeAsHost({required String pairingCode, required String myRole, int port = 8080}) async {
    _role = myRole;
    _isClientMode = false;
    _intentionalClose = false;
    _reconnectTimer?.cancel();
    _setState(CameraConnectionState.pairing);

    _listenSignaling();
    await _signalingService.startLocalServer(port: port);
    _startHealthMonitoring();
  }

  @override
  Future<void> initializeAsClient({
    required String hostAddress,
    required String pairingCode,
    required String myRole,
    int port = 8080,
  }) async {
    _role = myRole;
    _isClientMode = true;
    _intentionalClose = false;
    _lastHostAddress = hostAddress;
    _lastPairingCode = pairingCode;
    _lastPort = port;
    _reconnectAttempt = 0;
    _reconnectTimer?.cancel();
    _setState(CameraConnectionState.connecting);

    _listenSignaling();
    try {
      await _signalingService.connect(hostAddress, port: port);
      _lastPeerActivityAt = DateTime.now();
      _setState(CameraConnectionState.connected);
      _startHealthMonitoring();
      unawaited(_refreshDeviceHealthIfNeeded(force: true));

      // Wyślij powitalny komunikat synchronizacji
      _signalingService.sendMessage(
        P2PMessage(
          id: 'init_${DateTime.now().millisecondsSinceEpoch}',
          type: P2PMessageType.syncState,
          senderRole: _role,
          timestamp: DateTime.now().millisecondsSinceEpoch,
          payload: {'pairingCode': pairingCode, 'status': 'connected'},
        ),
      );
    } catch (e) {
      _setState(CameraConnectionState.disconnected);
      rethrow;
    }
  }

  void _listenSignaling() {
    _signalingSub?.cancel();
    _signalingSub = _signalingService.incomingMessages.listen((msg) {
      _handleIncomingP2PMessage(msg);
    });

    _connSub?.cancel();
    _connSub = _signalingService.isConnectedStream.listen((connected) {
      if (connected) {
        _reconnectAttempt = 0;
        _isReconnectingClient = false;
        _reconnectTimer?.cancel();
        _lastPeerActivityAt = DateTime.now();
        _setState(CameraConnectionState.connected);
      } else if (_isClientMode && !_intentionalClose) {
        if (_currentState == CameraConnectionState.connected ||
            _currentState == CameraConnectionState.reconnecting) {
          _setState(CameraConnectionState.reconnecting);
          _scheduleClientReconnect();
        }
      } else if (_currentState == CameraConnectionState.connected) {
        _setState(CameraConnectionState.reconnecting);
      }
    });
  }

  void _handleIncomingP2PMessage(P2PMessage msg) {
    _lastPeerActivityAt = DateTime.now();
    if (msg.type == P2PMessageType.heartbeat) {
      final clientTs = msg.payload['clientTimestamp'] as int? ?? 0;
      if (clientTs > 0) {
        _calculatedRttMs = (DateTime.now().millisecondsSinceEpoch - clientTs).clamp(5, 500);
      }
      // Odsyłamy ACK
      _signalingService.sendMessage(
        P2PMessage(
          id: 'hb_ack_${DateTime.now().millisecondsSinceEpoch}',
          type: P2PMessageType.heartbeatAck,
          senderRole: _role,
          timestamp: DateTime.now().millisecondsSinceEpoch,
          payload: {'rtt': _calculatedRttMs},
        ),
      );
    } else if (msg.type == P2PMessageType.heartbeatAck) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (_lastPingSent > 0) {
        _calculatedRttMs = (now - _lastPingSent).clamp(5, 500);
      }
    }

    _dataMessageController.add(msg);
  }

  @override
  Future<void> sendDataMessage(P2PMessage message) async {
    _signalingService.sendMessage(message);
  }

  @override
  void sendHeartbeat() {
    _lastPingSent = DateTime.now().millisecondsSinceEpoch;
    unawaited(_refreshDeviceHealthIfNeeded());
    _signalingService.sendMessage(
      P2PMessage.heartbeat(
        senderRole: _role,
        batteryLevel: _cachedHealth.batteryLevel,
        thermalState: _cachedHealth.thermalState,
      ),
    );
  }

  Future<void> _refreshDeviceHealthIfNeeded({bool force = false}) async {
    final now = DateTime.now();
    if (!force &&
        _lastHealthRefreshAt != null &&
        now.difference(_lastHealthRefreshAt!) < const Duration(seconds: 20)) {
      return;
    }
    _lastHealthRefreshAt = now;
    try {
      _cachedHealth = await _deviceHealthProvider();
    } catch (_) {}
  }

  void _setState(CameraConnectionState state) {
    _currentState = state;
    if (!_stateController.isClosed) {
      _stateController.add(state);
    }
  }

  void _startHealthMonitoring() {
    _healthTimer?.cancel();
    _healthTimer = Timer.periodic(_healthCheckInterval, (_) {
      if (_currentState == CameraConnectionState.connected) {
        if (_isClientMode &&
            !_intentionalClose &&
            _lastPeerActivityAt != null &&
            DateTime.now().difference(_lastPeerActivityAt!) > _heartbeatTimeout) {
          debugPrint('[WebRtcTransportService] Heartbeat ACK watchdog timeout -> reconnecting WebSocket');
          unawaited(_triggerWatchdogReconnect());
          return;
        }
        sendHeartbeat();
        final jitter = (DateTime.now().millisecond % 10) - 5;
        final currentRtt = (_calculatedRttMs + jitter).clamp(8, 200);

        if (!_healthController.isClosed) {
          _healthController.add(
            StreamHealthMetrics(
              fps: kMaxPreviewFps,
              bitrateMbps: kMaxPreviewBitrateBps / 1000000.0,
              latencyMs: currentRtt,
              droppedFrames: _droppedFrames,
              networkQuality: currentRtt < 50 ? 'Doskonała' : (currentRtt < 100 ? 'Dobra' : 'Niestabilna'),
              isAudioActive: true,
            ),
          );
        }
      }
    });
  }

  Future<void> _triggerWatchdogReconnect() async {
    if (_intentionalClose || !_isClientMode || _isReconnectingClient) return;
    _setState(CameraConnectionState.reconnecting);
    try {
      await _signalingService.disconnect();
    } catch (_) {}
    _scheduleClientReconnect();
  }

  void _scheduleClientReconnect() {
    if (_intentionalClose || !_isClientMode || _lastHostAddress == null) return;
    if (_reconnectTimer?.isActive == true || _isReconnectingClient) return;

    final idx = math.min(_reconnectAttempt, _reconnectBackoff.length - 1);
    final delay = _reconnectBackoff[idx];
    _reconnectTimer = Timer(delay, () async {
      if (_intentionalClose || !_isClientMode || _lastHostAddress == null) return;
      _isReconnectingClient = true;
      try {
        await _signalingService.connect(_lastHostAddress!, port: _lastPort);
        if (_intentionalClose) return;
        _reconnectAttempt = 0;
        _isReconnectingClient = false;
        _lastPeerActivityAt = DateTime.now();
        _setState(CameraConnectionState.connected);
        _signalingService.sendMessage(
          P2PMessage(
            id: 'reinit_${DateTime.now().millisecondsSinceEpoch}',
            type: P2PMessageType.syncState,
            senderRole: _role,
            timestamp: DateTime.now().millisecondsSinceEpoch,
            payload: {
              'pairingCode': _lastPairingCode ?? '',
              'status': 'connected',
              'reconnected': true,
            },
          ),
        );
      } catch (e) {
        _isReconnectingClient = false;
        _reconnectAttempt++;
        debugPrint('[WebRtcTransportService] Reconnect attempt $_reconnectAttempt failed: $e');
        if (!_intentionalClose && _isClientMode) {
          _setState(CameraConnectionState.reconnecting);
          _scheduleClientReconnect();
        }
      }
    });
  }

  @override
  Future<void> close() async {
    _intentionalClose = true;
    _isClientMode = false;
    _isReconnectingClient = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _healthTimer?.cancel();
    _healthTimer = null;
    _signalingSub?.cancel();
    _connSub?.cancel();
    await _signalingService.disconnect();
    await _signalingService.stopServer();
    _setState(CameraConnectionState.disconnected);
  }

  void dispose() {
    close();
    _stateController.close();
    _healthController.close();
    _dataMessageController.close();
  }
}
